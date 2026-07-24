/**
 * @description
 * Reconciles desired manager state with the actual production sandbox state.
 *
 * This class is the heart of the "eventual consistency" model. Claim and delete
 * requests update local records quickly, while reconciliation later checks the
 * production Tooling API, creates missing clones, advances long-running creation
 * records, and retries deletes that Salesforce could not perform yet.
 */
public with sharing class SandboxManagerReconciler {
    /**
     * @description
     * Maximum number of mutating production callouts (create, refresh, activate,
     * delete) one reconciliation pass may perform.
     *
     * Apex allows 100 callouts per transaction, and the read-side snapshot queries
     * already consume some of them. Without a cap, a large DesiredAvailableCount__c
     * or a bulk template deactivation would exceed the limit with an uncatchable
     * LimitException, roll back the whole pass, and then fail identically on every
     * retry. Deferred work is left in a queued status (for example
     * WaitingForCapacity or DeleteRequested) and continues on the next scheduled
     * run a few minutes later.
     */
    @TestVisible
    private static Integer maxMutatingCalloutsPerRun = 20;

    /**
     * @description User-visible note stored on records whose production work was deferred to the next run.
     */
    @TestVisible
    private static final String MUTATION_BUDGET_MESSAGE =
        'Deferred: this reconciliation run reached its production request budget. The next scheduled run continues automatically.';

    /**
     * @description Production API adapter used for all Tooling API reads and lifecycle mutations.
     */
    private final SandboxProductionApi productionApi;
    /**
     * @description Mutating production callouts already performed in this pass.
     */
    private Integer mutatingCalloutsUsed = 0;
    /**
     * @description Per-run local reservations that prevent this pass from overcommitting one license bucket.
     */
    private Map<String, Integer> capacitySlotsReservedThisRun = new Map<String, Integer>();
    /**
     * @description
     * Production sandbox inventory loaded once at the start of the pass.
     *
     * Sharing one inventory across capacity checks, source lookups, and the remote
     * snapshot keeps the whole pass to a single listSandboxes() callout instead of
     * one per template or per planned clone.
     */
    private List<SandboxRemoteInfo> productionInventory;
    /**
     * @description Pass-wide production sandbox inventory keyed by lower-case sandbox name.
     */
    private Map<String, SandboxRemoteInfo> productionInventoryByLowerName;

    /**
     * @description
     * Bulk snapshot of the production org for one reconciliation pass.
     *
     * Reconciliation must keep every current local Sandbox Instance aligned
     * with production, but Apex only allows 100 callouts per transaction. This
     * snapshot lets the reconciler resolve remote existence and process state
     * with a small number of bulk Tooling API calls instead of one callout per
     * sandbox.
     */
    private class RemoteStateSnapshot {
        /**
         * @description Current production SandboxInfo records keyed by lower-case sandbox name.
         */
        public Map<String, SandboxRemoteInfo> sandboxByLowerName = new Map<String, SandboxRemoteInfo>();
        /**
         * @description Latest production SandboxProcess records keyed by SandboxInfo id.
         */
        public Map<String, SandboxRemoteProcess> latestProcessBySandboxInfoId = new Map<String, SandboxRemoteProcess>();
    }

    /**
     * @description Creates a reconciler backed by the supplied production API adapter.
     */
    public SandboxManagerReconciler(SandboxProductionApi productionApi) {
        this.productionApi = productionApi;
    }

    /**
     * @description
     * Runs one full reconciliation pass.
     *
     * The pass first synchronizes existing in-flight records, then marks unused
     * pool sandboxes from inactive templates for deletion, maintains scheduled
     * refresh singleton templates, and finally calculates missing pool capacity.
     * DML is collected and executed under the package bypass so the trigger guard
     * does not block trusted maintenance.
     */
    public void reconcileAllTemplates() {
        List<Sandbox_Instance__c> instanceUpdates = new List<Sandbox_Instance__c>();
        List<Sandbox_Instance__c> instanceInserts = new List<Sandbox_Instance__c>();
        Map<Id, Sandbox_Template__c> templateUpdatesById = new Map<Id, Sandbox_Template__c>();

        syncExistingSandboxes(instanceUpdates, templateUpdatesById);
        planInactiveTemplateCleanup(instanceUpdates);
        planScheduledRefreshTemplates(instanceUpdates, instanceInserts, templateUpdatesById);
        planMissingCapacity(instanceUpdates, instanceInserts, templateUpdatesById);

        SandboxManagerDmlGuard.enableBypass();
        try {
            if (!instanceUpdates.isEmpty()) {
                update as system mergeInstanceUpdates(instanceUpdates);
            }
            if (!instanceInserts.isEmpty()) {
                insert as system instanceInserts;
            }
            if (!templateUpdatesById.isEmpty()) {
                update as system templateUpdatesById.values();
            }
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
    }

    /**
     * @description
     * Multiple reconciliation stages can legitimately touch the same instance in
     * one pass. For example, stable-state polling can confirm that an available
     * sandbox still exists, while later pool-capacity planning can decide that
     * the same sandbox should be deleted because the desired count was reduced.
     * Salesforce DML rejects duplicate ids in a single update list, so later
     * stage decisions intentionally override earlier observations.
     */
    private static List<Sandbox_Instance__c> mergeInstanceUpdates(List<Sandbox_Instance__c> instanceUpdates) {
        Map<Id, Sandbox_Instance__c> mergedById = new Map<Id, Sandbox_Instance__c>();
        for (Sandbox_Instance__c instanceUpdate : instanceUpdates) {
            Sandbox_Instance__c merged = mergedById.get(instanceUpdate.Id);
            if (merged == null) {
                merged = new Sandbox_Instance__c(Id = instanceUpdate.Id);
                mergedById.put(instanceUpdate.Id, merged);
            }
            if (isHistoricalFinalStatus(merged.Status__c)
                && instanceUpdate.isSet(Sandbox_Instance__c.Status__c)
                && !isHistoricalFinalStatus(instanceUpdate.Status__c)
            ) {
                continue;
            }
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.Status__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.SalesforceSandboxId__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.LastKnownRemoteStatus__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.LastError__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.LastSyncAt__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.DeleteRequestedAt__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.ClaimedBy__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.ClaimedAt__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.Ticket__c);
            copyIfSet(instanceUpdate, merged, Sandbox_Instance__c.ClaimDescription__c);
        }
        return mergedById.values();
    }

    /**
     * @description Copies one field only when a partial SObject update explicitly set it.
     */
    private static void copyIfSet(Sandbox_Instance__c source, Sandbox_Instance__c target, Schema.SObjectField field) {
        if (source.isSet(field)) {
            target.put(field, source.get(field));
        }
    }

    /**
     * @description
     * Removes unused capacity when an admin deactivates a template.
     *
     * Claimed sandboxes stay untouched because a developer may still be working
     * in them and owns the delete decision. Unclaimed pool capacity is different:
     * Available sandboxes and in-flight creates no longer serve any active pool,
     * so they are moved into the same delete lifecycle used by user-requested
     * deletes. The actual production delete may still be retried later.
     */
    private void planInactiveTemplateCleanup(List<Sandbox_Instance__c> updates) {
        for (Sandbox_Instance__c sandbox : [
            SELECT Id, Template__c, Template__r.Active__c, Status__c, ClaimedBy__c
            FROM Sandbox_Instance__c
            WHERE Template__r.Active__c = false
            AND Template__r.ManagementMode__c = 'Pool'
            AND Status__c IN ('Available', 'WaitingForCapacity', 'CreateRequested', 'Creating', 'Failed') WITH SYSTEM_MODE]) {
            updates.add(new Sandbox_Instance__c(
                Id = sandbox.Id,
                Status__c = 'DeleteRequested',
                DeleteRequestedAt__c = System.now(),
                LastSyncAt__c = System.now()
            ));
        }
    }

    /**
     * @description
     * Synchronizes local records whose production state can still change.
     */
    private void syncExistingSandboxes(
        List<Sandbox_Instance__c> updates,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        List<Sandbox_Instance__c> sandboxes = [
            SELECT Id, Template__c, SandboxName__c, Status__c, SalesforceSandboxId__c,
                   LastKnownRemoteStatus__c, LastError__c,
                   Template__r.Name, Template__r.SourceSandboxName__c, Template__r.ReleaseChannel__c,
                   Template__r.SandboxLicenseType__c, Template__r.ManagementMode__c,
                   Template__r.RefreshEveryDays__c, Template__r.AutoActivateRefresh__c
            FROM Sandbox_Instance__c
            WHERE Status__c NOT IN ('Deleted', 'FinalFailed') WITH SYSTEM_MODE];
        RemoteStateSnapshot remoteState = loadRemoteStateSnapshot(sandboxes);

        for (Sandbox_Instance__c sandbox : sandboxes) {
            try {
                if (sandbox.Status__c == 'WaitingForCapacity') {
                    syncWaitingForCapacity(sandbox, updates, templateUpdatesById);
                } else if (sandbox.Status__c == 'Failed'
                    && String.isBlank(sandbox.SalesforceSandboxId__c)
                    && isDuplicateSandboxNameError(sandbox.LastError__c)
                ) {
                    updates.add(new Sandbox_Instance__c(
                        Id = sandbox.Id,
                        Status__c = 'FinalFailed',
                        LastSyncAt__c = System.now()
                    ));
                } else if (isRemoteProcessStatus(sandbox.Status__c)) {
                    syncRemoteProcessStatus(sandbox, updates, templateUpdatesById, remoteState);
                } else if (isDeleteStatus(sandbox.Status__c)) {
                    syncDeleteStatus(sandbox, updates, remoteState);
                } else {
                    syncStableRemoteState(sandbox, updates, templateUpdatesById, remoteState);
                }
            } catch (Exception ex) {
                Sandbox_Instance__c failure = new Sandbox_Instance__c(
                    Id = sandbox.Id,
                    LastError__c = ex.getMessage(),
                    LastSyncAt__c = System.now()
                );
                if (sandbox.Status__c == 'WaitingForCapacity' && isDuplicateSandboxNameError(ex)) {
                    failure.Status__c = 'FinalFailed';
                }
                updates.add(failure);
            }
        }
    }

    /**
     * @description
     * Lazily loads the production sandbox inventory once per pass and indexes it by
     * name. Loading is deferred until something actually needs production state, so a
     * fully idle reconciliation (no instances and no active templates) makes no
     * Tooling API callout at all.
     */
    private List<SandboxRemoteInfo> inventory() {
        if (productionInventory == null) {
            productionInventory = productionApi.listSandboxes();
            productionInventoryByLowerName = new Map<String, SandboxRemoteInfo>();
            for (SandboxRemoteInfo remoteSandbox : productionInventory) {
                if (!String.isBlank(remoteSandbox.sandboxName)) {
                    productionInventoryByLowerName.put(remoteSandbox.sandboxName.toLowerCase(), remoteSandbox);
                }
            }
        }
        return productionInventory;
    }

    /**
     * @description Resolves a production sandbox from the pass-wide inventory by name.
     */
    private SandboxRemoteInfo remoteByName(String sandboxName) {
        if (String.isBlank(sandboxName)) {
            return null;
        }
        inventory();
        return productionInventoryByLowerName.get(sandboxName.toLowerCase());
    }

    /**
     * @description Loads production process state for all local instances, reusing the pass-wide inventory.
     */
    private RemoteStateSnapshot loadRemoteStateSnapshot(List<Sandbox_Instance__c> sandboxes) {
        RemoteStateSnapshot remoteState = new RemoteStateSnapshot();
        if (sandboxes == null || sandboxes.isEmpty()) {
            return remoteState;
        }
        remoteState.sandboxByLowerName = inventory() == null ? remoteState.sandboxByLowerName : productionInventoryByLowerName;

        Set<String> sandboxInfoIds = new Set<String>();
        for (Sandbox_Instance__c sandbox : sandboxes) {
            if (!String.isBlank(sandbox.SalesforceSandboxId__c)) {
                sandboxInfoIds.add(sandbox.SalesforceSandboxId__c);
            }
            SandboxRemoteInfo remoteInfo = remoteInfoFromSnapshot(sandbox, remoteState, false);
            if (remoteInfo != null && !String.isBlank(remoteInfo.sandboxInfoId)) {
                sandboxInfoIds.add(remoteInfo.sandboxInfoId);
            }
        }
        remoteState.latestProcessBySandboxInfoId = productionApi.getLatestProcessesBySandboxInfoId(sandboxInfoIds);
        return remoteState;
    }

    /**
     * @description
     * Re-checks license capacity for a reserved sandbox name/index and starts the
     * actual clone as soon as production has room for it.
     */
    private void syncWaitingForCapacity(
        Sandbox_Instance__c sandbox,
        List<Sandbox_Instance__c> updates,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        if (!hasMutationBudget()) {
            updates.add(new Sandbox_Instance__c(
                Id = sandbox.Id,
                LastError__c = MUTATION_BUDGET_MESSAGE,
                LastSyncAt__c = System.now()
            ));
            return;
        }

        SandboxCapacityService.CapacityCheckResult capacityCheck =
            new SandboxCapacityService(productionApi, inventory()).checkCreateCapacity(sandbox.Template__r);
        syncTemplateLicenseType(sandbox.Template__r, capacityCheck, templateUpdatesById);

        if (!canReserveCapacitySlot(capacityCheck, true)) {
            updates.add(new Sandbox_Instance__c(
                Id = sandbox.Id,
                LastError__c = capacityCheck.message,
                LastSyncAt__c = System.now()
            ));
            return;
        }

        SandboxRemoteInfo remote = createClone(sandbox.Template__r, sandbox.SandboxName__c);
        consumeMutationBudget();
        reserveCapacitySlot(capacityCheck);
        updates.add(new Sandbox_Instance__c(
            Id = sandbox.Id,
            Status__c = 'Creating',
            SalesforceSandboxId__c = remote.sandboxInfoId,
            LastKnownRemoteStatus__c = remote.status,
            LastError__c = null,
            LastSyncAt__c = System.now()
        ));
    }

    /**
     * @description
     * Advances CreateRequested/Creating records based on the latest SandboxProcess.
     */
    private void syncRemoteProcessStatus(
        Sandbox_Instance__c sandbox,
        List<Sandbox_Instance__c> updates,
        Map<Id, Sandbox_Template__c> templateUpdatesById,
        RemoteStateSnapshot remoteState
    ) {
        SandboxRemoteInfo remoteInfo = remoteInfoFromSnapshot(sandbox, remoteState, true);
        SandboxRemoteProcess process = latestCreateProcess(remoteInfo, remoteState.latestProcessBySandboxInfoId);

        Sandbox_Instance__c updateRecord = new Sandbox_Instance__c(
            Id = sandbox.Id,
            SalesforceSandboxId__c = remoteInfo == null ? sandbox.SalesforceSandboxId__c : remoteInfo.sandboxInfoId,
            LastSyncAt__c = System.now(),
            LastKnownRemoteStatus__c = process == null ? null : process.status
        );

        if (process == null) {
            updateRecord.Status__c = 'Creating';
        } else if (process.canonicalStatus == 'Completed') {
            updateRecord.Status__c = 'Available';
            updateRecord.LastError__c = null;
            if (isScheduledRefreshTemplate(sandbox.Template__r)) {
                Sandbox_Template__c templateUpdate = templateUpdate(templateUpdatesById, sandbox.Template__c);
                templateUpdate.LastRefreshCompletedAt__c = System.now();
                templateUpdate.NextRefreshAt__c = nextRefreshAt(
                    System.now(),
                    sandbox.Template__r.RefreshEveryDays__c,
                    sandbox.Template__r.SandboxLicenseType__c
                );
            }
        } else if (process.canonicalStatus == 'Failed') {
            updateRecord.Status__c = 'Failed';
            updateRecord.LastError__c = 'Remote sandbox process ended with status ' + process.status + '.';
        } else if (process.canonicalStatus == 'ActivationPending') {
            handleActivationPending(sandbox, process, updateRecord);
        } else if (process.canonicalStatus == 'Deleted') {
            updateRecord.Status__c = 'Deleted';
            updateRecord.LastKnownRemoteStatus__c = 'Deleted';
        } else {
            updateRecord.Status__c = 'Creating';
        }

        updates.add(updateRecord);
    }

    /**
     * @description Polls production for locally stable records so manual production changes are detected.
     */
    private void syncStableRemoteState(
        Sandbox_Instance__c sandbox,
        List<Sandbox_Instance__c> updates,
        Map<Id, Sandbox_Template__c> templateUpdatesById,
        RemoteStateSnapshot remoteState
    ) {
        SandboxRemoteInfo remoteInfo = remoteInfoFromSnapshot(sandbox, remoteState, false);
        Sandbox_Instance__c updateRecord = new Sandbox_Instance__c(
            Id = sandbox.Id,
            LastSyncAt__c = System.now()
        );

        if (remoteInfo == null) {
            updateRecord.Status__c = 'Deleted';
            updateRecord.SalesforceSandboxId__c = null;
            updateRecord.LastKnownRemoteStatus__c = 'Deleted';
            updateRecord.LastError__c = 'Sandbox no longer exists in production: ' + sandbox.SandboxName__c + '.';
            updates.add(updateRecord);
            return;
        }

        updateRecord.SalesforceSandboxId__c = remoteInfo.sandboxInfoId;
        SandboxRemoteProcess process = latestCreateProcess(remoteInfo, remoteState.latestProcessBySandboxInfoId);
        if (process == null || process.canonicalStatus == 'Completed') {
            updateRecord.LastKnownRemoteStatus__c = process == null ? sandbox.LastKnownRemoteStatus__c : process.status;
            updateRecord.LastError__c = null;
            updates.add(updateRecord);
            return;
        }

        if (process.canonicalStatus == 'Failed') {
            updateRecord.Status__c = 'Failed';
            updateRecord.LastKnownRemoteStatus__c = process.status;
            updateRecord.LastError__c = 'Remote sandbox process ended with status ' + process.status + '.';
        } else if (process.canonicalStatus == 'ActivationPending') {
            handleActivationPending(sandbox, process, updateRecord);
        } else if (process.canonicalStatus == 'Deleted') {
            updateRecord.Status__c = 'Deleted';
            updateRecord.LastKnownRemoteStatus__c = 'Deleted';
            updateRecord.LastError__c = null;
        } else if (process.canonicalStatus == 'Deleting') {
            updateRecord.Status__c = 'Deleting';
            updateRecord.LastKnownRemoteStatus__c = process.status;
        } else if (sandbox.Status__c == 'Claimed') {
            updateRecord.LastKnownRemoteStatus__c = process.status;
            updateRecord.LastError__c = 'Remote sandbox process is currently in progress with status ' + process.status + '.';
        } else {
            updateRecord.Status__c = 'Refreshing';
            updateRecord.LastKnownRemoteStatus__c = process.status;
            updateRecord.LastError__c = null;
        }
        updates.add(updateRecord);
    }

    /**
     * @description
     * Handles a completed-but-not-yet-active refresh process.
     *
     * Salesforce can leave refreshed sandboxes in Pending Activation even when the
     * refresh was requested with AutoActivate=true. Scheduled Refresh templates are
     * intended to become usable without manual setup work, so the reconciler issues
     * the explicit activation action whenever the template still wants automatic
     * activation. Pool clone creation is left in ActivationPending because pool
     * templates do not currently model refresh activation.
     */
    private void handleActivationPending(
        Sandbox_Instance__c sandbox,
        SandboxRemoteProcess process,
        Sandbox_Instance__c updateRecord
    ) {
        updateRecord.Status__c = 'ActivationPending';
        updateRecord.LastKnownRemoteStatus__c = process.status;
        updateRecord.LastError__c = null;

        if (!isScheduledRefreshTemplate(sandbox.Template__r)
            || sandbox.Template__r.AutoActivateRefresh__c == false
            || String.isBlank(process.sandboxProcessId)
            || !hasMutationBudget()
        ) {
            return;
        }

        productionApi.activateSandboxProcess(process.sandboxProcessId);
        consumeMutationBudget();
    }

    /**
     * @description
     * Maintains templates that manage exactly one fixed sandbox and periodically
     * refresh it from the configured source sandbox. Existing production sandboxes
     * can be adopted by name; missing ones are created as initial clones.
     */
    private void planScheduledRefreshTemplates(
        List<Sandbox_Instance__c> instanceUpdates,
        List<Sandbox_Instance__c> instanceInserts,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        Map<Id, Sandbox_Instance__c> instanceByTemplate = new Map<Id, Sandbox_Instance__c>();
        for (Sandbox_Instance__c sandbox : [
            SELECT Id, Template__c, SandboxName__c, Status__c, SalesforceSandboxId__c, LastSyncAt__c
            FROM Sandbox_Instance__c
            WHERE Template__r.ManagementMode__c = 'ScheduledRefresh'
            AND Status__c NOT IN ('Deleted', 'FinalFailed')
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC
        ]) {
            if (!instanceByTemplate.containsKey(sandbox.Template__c)) {
                instanceByTemplate.put(sandbox.Template__c, sandbox);
            }
        }

        for (Sandbox_Template__c template : [
            SELECT Id, Name, SourceSandboxName__c, ManagedSandboxName__c, ReleaseChannel__c,
                   ManagementMode__c, Active__c, SandboxLicenseType__c, RefreshEveryDays__c,
                   NextRefreshAt__c, AutoActivateRefresh__c, AdoptExistingSandbox__c
            FROM Sandbox_Template__c
            WHERE Active__c = true
            AND ManagementMode__c = 'ScheduledRefresh'
            WITH SYSTEM_MODE ORDER BY Name ASC
        ]) {
            try {
                planScheduledRefreshTemplate(template, instanceByTemplate.get(template.Id), instanceUpdates, instanceInserts, templateUpdatesById);
            } catch (Exception ex) {
                Sandbox_Instance__c existing = instanceByTemplate.get(template.Id);
                if (existing != null) {
                    instanceUpdates.add(new Sandbox_Instance__c(
                        Id = existing.Id,
                        LastError__c = ex.getMessage(),
                        LastSyncAt__c = System.now()
                    ));
                } else if (!String.isBlank(template.ManagedSandboxName__c)) {
                    instanceInserts.add(new Sandbox_Instance__c(
                        Template__c = template.Id,
                        SandboxName__c = template.ManagedSandboxName__c,
                        Index__c = 0,
                        Status__c = 'Failed',
                        LastError__c = ex.getMessage(),
                        LastSyncAt__c = System.now()
                    ));
                } else {
                    throw ex;
                }
            }
        }
    }

    /**
     * @description Plans the lifecycle action for one scheduled-refresh template and its singleton instance.
     */
    private void planScheduledRefreshTemplate(
        Sandbox_Template__c template,
        Sandbox_Instance__c existing,
        List<Sandbox_Instance__c> instanceUpdates,
        List<Sandbox_Instance__c> instanceInserts,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        syncScheduledTemplateLicenseType(template, templateUpdatesById);
        validateScheduledRefreshTemplate(template);

        if (existing == null) {
            SandboxRemoteInfo remote = productionApi.findSandboxByName(template.ManagedSandboxName__c);
            if (remote == null) {
                if (!hasMutationBudget()) {
                    return;
                }
                SandboxRemoteInfo created = createClone(template, template.ManagedSandboxName__c);
                consumeMutationBudget();
                instanceInserts.add(newManagedSingletonInstance(template, created, 'Creating'));
                templateUpdate(templateUpdatesById, template.Id).LastRefreshStartedAt__c = System.now();
                return;
            }
            ensureManagedSandboxCanBeAdopted(template);
            instanceInserts.add(newManagedSingletonInstance(template, remote, 'Available'));
            templateUpdate(templateUpdatesById, template.Id).NextRefreshAt__c = nextRefreshAt(
                System.now(),
                template.RefreshEveryDays__c,
                template.SandboxLicenseType__c
            );
            return;
        }

        if (existing.Status__c == 'Failed') {
            retryFailedScheduledRefreshTemplate(template, existing, instanceUpdates, templateUpdatesById);
            return;
        }
        if (isRemoteProcessStatus(existing.Status__c)) {
            return;
        }
        if (existing.Status__c == 'Claimed') {
            instanceUpdates.add(new Sandbox_Instance__c(
                Id = existing.Id,
                Status__c = 'Available',
                ClaimedBy__c = null,
                ClaimedAt__c = null,
                Ticket__c = null,
                ClaimDescription__c = null,
                LastError__c = 'Claim was cleared because scheduled refresh sandboxes cannot be claimed.',
                LastSyncAt__c = System.now()
            ));
            existing.Status__c = 'Available';
        }
        if (existing.Status__c != 'Available') {
            return;
        }
        if (template.NextRefreshAt__c == null || template.NextRefreshAt__c > System.now()) {
            return;
        }

        SandboxRemoteInfo remote = productionApi.findSandboxByName(existing.SandboxName__c);
        if (remote == null) {
            instanceUpdates.add(new Sandbox_Instance__c(
                Id = existing.Id,
                Status__c = 'Failed',
                LastError__c = 'Managed sandbox no longer exists in production: ' + existing.SandboxName__c + '.',
                LastSyncAt__c = System.now()
            ));
            return;
        }

        SandboxRemoteInfo refreshSource = productionApi.findSandboxByName(template.SourceSandboxName__c);
        if (refreshSource == null) {
            instanceUpdates.add(new Sandbox_Instance__c(
                Id = existing.Id,
                LastError__c = 'Refresh source sandbox not found in production: ' + template.SourceSandboxName__c + '.',
                LastSyncAt__c = System.now()
            ));
            return;
        }

        if (!hasMutationBudget()) {
            instanceUpdates.add(new Sandbox_Instance__c(
                Id = existing.Id,
                LastError__c = MUTATION_BUDGET_MESSAGE,
                LastSyncAt__c = System.now()
            ));
            return;
        }
        productionApi.refreshSandbox(remote.sandboxInfoId, refreshSource.sandboxInfoId, template.AutoActivateRefresh__c != false);
        consumeMutationBudget();
        instanceUpdates.add(new Sandbox_Instance__c(
            Id = existing.Id,
            Status__c = 'Refreshing',
            SalesforceSandboxId__c = remote.sandboxInfoId,
            LastKnownRemoteStatus__c = 'RefreshRequested',
            LastError__c = null,
            LastSyncAt__c = System.now()
        ));
        templateUpdate(templateUpdatesById, template.Id).LastRefreshStartedAt__c = System.now();
    }

    /**
     * @description Retries the appropriate production request for a recoverable failed scheduled-refresh instance.
     */
    private void retryFailedScheduledRefreshTemplate(
        Sandbox_Template__c template,
        Sandbox_Instance__c existing,
        List<Sandbox_Instance__c> instanceUpdates,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        SandboxRemoteInfo remote = productionApi.findSandboxByName(template.ManagedSandboxName__c);
        if (remote == null) {
            if (!hasMutationBudget()) {
                return;
            }
            SandboxRemoteInfo created = createClone(template, template.ManagedSandboxName__c);
            consumeMutationBudget();
            instanceUpdates.add(new Sandbox_Instance__c(
                Id = existing.Id,
                Status__c = 'Creating',
                SalesforceSandboxId__c = created.sandboxInfoId,
                LastKnownRemoteStatus__c = created.status,
                LastError__c = null,
                LastSyncAt__c = System.now()
            ));
            templateUpdate(templateUpdatesById, template.Id).LastRefreshStartedAt__c = System.now();
            return;
        }

        ensureManagedSandboxCanBeAdopted(template);
        instanceUpdates.add(new Sandbox_Instance__c(
            Id = existing.Id,
            SandboxName__c = template.ManagedSandboxName__c,
            Status__c = 'Available',
            SalesforceSandboxId__c = remote.sandboxInfoId,
            LastKnownRemoteStatus__c = remote.status,
            LastError__c = null,
            LastSyncAt__c = System.now()
        ));
        templateUpdate(templateUpdatesById, template.Id).NextRefreshAt__c = nextRefreshAt(
            System.now(),
            template.RefreshEveryDays__c,
            template.SandboxLicenseType__c
        );
    }

    /**
     * @description Requires explicit adoption before taking control of an already existing managed sandbox.
     */
    private static void ensureManagedSandboxCanBeAdopted(Sandbox_Template__c template) {
        if (template.AdoptExistingSandbox__c == true) {
            return;
        }
        throw new SandboxManagerException(
            'Managed sandbox already exists in production: ' + template.ManagedSandboxName__c +
            '. Enable Adopt Existing Sandbox on the template if Sandbox Manager should take control of it.'
        );
    }

    /**
     * @description Builds the local instance record for a scheduled-refresh singleton sandbox.
     */
    private static Sandbox_Instance__c newManagedSingletonInstance(Sandbox_Template__c template, SandboxRemoteInfo remote, String status) {
        return new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = template.ManagedSandboxName__c,
            Index__c = 0,
            Status__c = status,
            SalesforceSandboxId__c = remote.sandboxInfoId,
            LastKnownRemoteStatus__c = remote.status,
            LastSyncAt__c = System.now()
        );
    }

    /**
     * @description Resolves the latest create process for a sandbox, preferring the bulk snapshot.
     */
    private SandboxRemoteProcess latestCreateProcess(
        SandboxRemoteInfo remoteInfo,
        Map<String, SandboxRemoteProcess> latestProcessBySandboxInfoId
    ) {
        if (remoteInfo == null) {
            return null;
        }
        if (latestProcessBySandboxInfoId != null && latestProcessBySandboxInfoId.containsKey(remoteInfo.sandboxInfoId)) {
            return latestProcessBySandboxInfoId.get(remoteInfo.sandboxInfoId);
        }
        return null;
    }

    /**
     * @description
     * Attempts or verifies production deletion for DeleteRequested/Deleting records.
     */
    private void syncDeleteStatus(
        Sandbox_Instance__c sandbox,
        List<Sandbox_Instance__c> updates,
        RemoteStateSnapshot remoteState
    ) {
        SandboxRemoteInfo remoteInfo = remoteInfoFromSnapshot(sandbox, remoteState, false);
        if (remoteInfo != null && sandbox.Status__c == 'DeleteRequested') {
            if (!hasMutationBudget()) {
                updates.add(new Sandbox_Instance__c(
                    Id = sandbox.Id,
                    LastError__c = MUTATION_BUDGET_MESSAGE,
                    LastSyncAt__c = System.now()
                ));
                return;
            }
            productionApi.deleteSandbox(remoteInfo.sandboxInfoId);
            consumeMutationBudget();
        }

        Sandbox_Instance__c updateRecord = new Sandbox_Instance__c(
            Id = sandbox.Id,
            LastSyncAt__c = System.now()
        );
        if (remoteInfo == null) {
            updateRecord.Status__c = 'Deleted';
            updateRecord.SalesforceSandboxId__c = null;
            updateRecord.LastKnownRemoteStatus__c = 'Deleted';
        } else {
            updateRecord.Status__c = 'Deleting';
            updateRecord.SalesforceSandboxId__c = remoteInfo.sandboxInfoId;
            updateRecord.LastKnownRemoteStatus__c = 'Deleting';
            updateRecord.LastError__c = null;
        }
        updates.add(updateRecord);
    }

    /**
     * @description
     * Creates missing sandbox clones so each active template reaches desired capacity.
     *
     * Available, WaitingForCapacity, CreateRequested, and Creating records count
     * toward capacity because each one already reserves a pool name and index.
     *
     * When MaxAgeDays__c is set, an unclaimed Available sandbox older than that
     * is still fully claimable (isPoolCapacityStatus/effectiveAvailable still
     * counts it) but is excluded from effectiveAvailableFresh, the count used to
     * decide how much *new* capacity to create. That makes the reconciler create
     * a replacement as if the aged sandbox didn't exist, while the aged sandbox
     * keeps serving claims in the meantime - never fewer immediately-claimable
     * sandboxes than desired. Once the replacement completes, effectiveAvailable
     * (which does count the aged sandbox) exceeds desiredAvailable, and the
     * existing oldest-first excess cleanup below retires the aged sandbox - it's
     * old by definition, so it's always the one picked first.
     */
    private void planMissingCapacity(
        List<Sandbox_Instance__c> instanceUpdates,
        List<Sandbox_Instance__c> inserts,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        Map<Id, List<Sandbox_Instance__c>> instancesByTemplate = new Map<Id, List<Sandbox_Instance__c>>();
        for (Sandbox_Instance__c sandbox : [
            SELECT Id, Template__c, SandboxName__c, Index__c, Status__c, CreatedDate
            FROM Sandbox_Instance__c
            WHERE Template__r.ManagementMode__c = 'Pool' WITH SYSTEM_MODE]) {
            if (!instancesByTemplate.containsKey(sandbox.Template__c)) {
                instancesByTemplate.put(sandbox.Template__c, new List<Sandbox_Instance__c>());
            }
            instancesByTemplate.get(sandbox.Template__c).add(sandbox);
        }

        for (Sandbox_Template__c template : [
            SELECT Id, Name, SourceSandboxName__c, CloneNamePrefix__c, DesiredAvailableCount__c,
                   ReleaseChannel__c, Active__c, SandboxLicenseType__c, MaxAgeDays__c
            FROM Sandbox_Template__c
            WHERE Active__c = true
            AND ManagementMode__c = 'Pool'
            WITH SYSTEM_MODE ORDER BY Name ASC
        ]) {
            List<Sandbox_Instance__c> existing = instancesByTemplate.containsKey(template.Id)
                ? instancesByTemplate.get(template.Id)
                : new List<Sandbox_Instance__c>();

            Datetime freshnessCutoff = maxAgeCutoff(template.MaxAgeDays__c);
            Integer effectiveAvailable = 0;
            Integer effectiveAvailableFresh = 0;
            Set<Integer> reservedIndices = new Set<Integer>();
            for (Sandbox_Instance__c sandbox : existing) {
                Integer sandboxIndex = sandbox.Index__c.intValue();
                if (isHistoricalFinalStatus(sandbox.Status__c)) {
                    continue;
                }
                reservedIndices.add(sandboxIndex);
                if (isPoolCapacityStatus(sandbox.Status__c)) {
                    effectiveAvailable++;
                    if (!isAgedOut(sandbox, freshnessCutoff)) {
                        effectiveAvailableFresh++;
                    }
                }
            }

            Integer desiredAvailable = template.DesiredAvailableCount__c.intValue();
            Integer excess = effectiveAvailable - desiredAvailable;
            if (excess > 0) {
                planExcessCapacityCleanup(template, existing, excess, instanceUpdates);
                continue;
            }

            Integer missing = desiredAvailable - effectiveAvailableFresh;
            if (missing <= 0) {
                continue;
            }

            Integer plannedCapacity = 0;
            Integer attempts = 0;
            Integer maxAttempts = Math.min(100, missing + 50);
            while (plannedCapacity < missing && attempts < maxAttempts) {
                attempts++;
                Integer nextIndex = nextFreeIndex(reservedIndices);
                String sandboxName = template.CloneNamePrefix__c + formatIndex(nextIndex);
                Sandbox_Instance__c capacityRecord = newCapacityInstanceOrWaitingRecord(
                    template,
                    nextIndex,
                    sandboxName,
                    templateUpdatesById
                );
                inserts.add(capacityRecord);
                reservedIndices.add(nextIndex);
                if (isPoolCapacityStatus(capacityRecord.Status__c)) {
                    plannedCapacity++;
                }
            }
        }
    }

    /**
     * @description
     * Trims an active template back down after DesiredAvailableCount__c is reduced.
     *
     * The oldest unclaimed capacity is removed first because those sandboxes have
     * existed the longest and are usually the least useful to keep warm. If two
     * records have the same CreatedDate, the higher index is removed first so low
     * numbers still remain preferred for future reuse. Claimed sandboxes are never
     * touched here; only unclaimed capacity that currently counts toward the pool
     * target is moved into the delete lifecycle.
     */
    private static void planExcessCapacityCleanup(
        Sandbox_Template__c template,
        List<Sandbox_Instance__c> existing,
        Integer excess,
        List<Sandbox_Instance__c> updates
    ) {
        List<Sandbox_Instance__c> deletionCandidates = new List<Sandbox_Instance__c>();
        for (Sandbox_Instance__c sandbox : existing) {
            if (isPoolCapacityStatus(sandbox.Status__c)) {
                deletionCandidates.add(sandbox);
            }
        }

        Integer deleteCount = Math.min(excess, deletionCandidates.size());
        for (Integer i = 0; i < deleteCount; i++) {
            Integer selectedIndex = oldestSandboxIndex(deletionCandidates);
            Sandbox_Instance__c sandbox = deletionCandidates[selectedIndex];
            deletionCandidates.remove(selectedIndex);
            updates.add(new Sandbox_Instance__c(
                Id = sandbox.Id,
                Status__c = 'DeleteRequested',
                DeleteRequestedAt__c = System.now(),
                LastSyncAt__c = System.now()
            ));
        }
    }

    /**
     * @description Creates a new pool instance record or a waiting reservation when production capacity is full.
     */
    private Sandbox_Instance__c newCapacityInstanceOrWaitingRecord(
        Sandbox_Template__c template,
        Integer indexValue,
        String sandboxName,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        if (!hasMutationBudget()) {
            return new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = sandboxName,
                Index__c = indexValue,
                Status__c = 'WaitingForCapacity',
                SalesforceSandboxId__c = null,
                LastKnownRemoteStatus__c = null,
                LastError__c = MUTATION_BUDGET_MESSAGE,
                LastSyncAt__c = System.now(),
                DeleteRequestedAt__c = null,
                ClaimedBy__c = null,
                ClaimedAt__c = null,
                Ticket__c = null,
                ClaimDescription__c = null
            );
        }
        try {
            return newCapacityInstance(template, indexValue, sandboxName, templateUpdatesById);
        } catch (Exception ex) {
            String blockedStatus = isDuplicateSandboxNameError(ex) ? 'FinalFailed' : 'WaitingForCapacity';
            return new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = sandboxName,
                Index__c = indexValue,
                Status__c = blockedStatus,
                SalesforceSandboxId__c = null,
                LastKnownRemoteStatus__c = null,
                LastError__c = ex.getMessage(),
                LastSyncAt__c = System.now(),
                DeleteRequestedAt__c = null,
                ClaimedBy__c = null,
                ClaimedAt__c = null,
                Ticket__c = null,
                ClaimDescription__c = null
            );
        }
    }

    /**
     * @description Creates a local pool instance that already has a production clone request in progress.
     */
    private Sandbox_Instance__c newCapacityInstance(
        Sandbox_Template__c template,
        Integer indexValue,
        String sandboxName,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        SandboxCapacityService.CapacityCheckResult capacityCheck =
            new SandboxCapacityService(productionApi, inventory()).checkCreateCapacity(template);
        syncTemplateLicenseType(template, capacityCheck, templateUpdatesById);

        Sandbox_Instance__c sandbox = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = sandboxName,
            Index__c = indexValue,
            LastSyncAt__c = System.now(),
            DeleteRequestedAt__c = null,
            ClaimedBy__c = null,
            ClaimedAt__c = null,
            Ticket__c = null,
            ClaimDescription__c = null
        );

        if (!canReserveCapacitySlot(capacityCheck, false)) {
            sandbox.Status__c = 'WaitingForCapacity';
            sandbox.SalesforceSandboxId__c = null;
            sandbox.LastKnownRemoteStatus__c = null;
            sandbox.LastError__c = capacityCheck.message;
            return sandbox;
        }

        SandboxRemoteInfo remote = createClone(template, sandboxName);
        consumeMutationBudget();
        reserveCapacitySlot(capacityCheck);
        sandbox.Status__c = 'Creating';
        sandbox.SalesforceSandboxId__c = remote.sandboxInfoId;
        sandbox.LastKnownRemoteStatus__c = remote.status;
        sandbox.LastError__c = null;
        return sandbox;
    }

    /**
     * @description Stores the template license type discovered from the source sandbox when it changed or was empty.
     */
    private void syncTemplateLicenseType(
        Sandbox_Template__c template,
        SandboxCapacityService.CapacityCheckResult capacityCheck,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        if (template.SandboxLicenseType__c != capacityCheck.licenseType) {
            templateUpdate(templateUpdatesById, template.Id).SandboxLicenseType__c = capacityCheck.licenseType;
            template.SandboxLicenseType__c = capacityCheck.licenseType;
        }
    }

    /**
     * @description Builds and submits a production clone request for one template/name pair.
     */
    private SandboxRemoteInfo createClone(Sandbox_Template__c template, String sandboxName) {
        SandboxCloneRequest request = new SandboxCloneRequest();
        request.newSandboxName = sandboxName;
        request.sourceSandboxName = template.SourceSandboxName__c;
        SandboxRemoteInfo source = remoteByName(template.SourceSandboxName__c);
        if (source != null) {
            request.sourceSandboxInfoId = source.sandboxInfoId;
        }
        request.description = 'Created by Sandbox Manager for template ' + template.Name;
        request.releaseChannel = template.ReleaseChannel__c;
        return productionApi.createClone(request);
    }

    /**
     * @description Validates fields required before creating or refreshing a scheduled singleton sandbox.
     */
    private static void validateScheduledRefreshTemplate(Sandbox_Template__c template) {
        if (String.isBlank(template.ManagedSandboxName__c)) {
            throw new SandboxManagerException('Managed Sandbox Name is required for Scheduled Refresh template ' + template.Name + '.');
        }
        if (template.RefreshEveryDays__c == null || template.RefreshEveryDays__c <= 0) {
            throw new SandboxManagerException('Refresh Every Days must be greater than zero for Scheduled Refresh template ' + template.Name + '.');
        }
        Integer minimumDays = SandboxLicenseTypes.minimumRefreshIntervalDays(template.SandboxLicenseType__c);
        if (minimumDays != null && template.RefreshEveryDays__c < minimumDays) {
            throw new SandboxManagerException(
                'Refresh Every Days must be at least ' + minimumDays +
                ' for sandbox license type ' + template.SandboxLicenseType__c +
                ' on Scheduled Refresh template ' + template.Name + '.'
            );
        }
    }

    /**
     * @description Updates a scheduled-refresh template with the source sandbox license type when needed.
     */
    private void syncScheduledTemplateLicenseType(
        Sandbox_Template__c template,
        Map<Id, Sandbox_Template__c> templateUpdatesById
    ) {
        String licenseType = new SandboxCapacityService(productionApi, inventory()).syncTemplateLicenseType(template);
        if (template.SandboxLicenseType__c != licenseType) {
            templateUpdate(templateUpdatesById, template.Id).SandboxLicenseType__c = licenseType;
            template.SandboxLicenseType__c = licenseType;
        }
    }

    /**
     * @description Returns true when the template is active and managed as a scheduled-refresh singleton.
     */
    private static Boolean isScheduledRefreshTemplate(Sandbox_Template__c template) {
        return template != null && template.ManagementMode__c == 'ScheduledRefresh';
    }

    /**
     * @description Returns true when local status should be driven by SandboxProcess polling.
     */
    private static Boolean isRemoteProcessStatus(String status) {
        return status == 'CreateRequested'
            || status == 'Creating'
            || status == 'RefreshRequested'
            || status == 'Refreshing'
            || status == 'ActivationPending'
            || status == 'Failed';
    }

    /**
     * @description Returns true when local status represents a usable or user-held sandbox.
     */
    private static Boolean isStableStatus(String status) {
        return status == 'Available'
            || status == 'Claimed';
    }

    /**
     * @description Returns true when local status belongs to the delete lifecycle.
     */
    private static Boolean isDeleteStatus(String status) {
        return status == 'DeleteRequested'
            || status == 'Deleting';
    }

    /**
     * @description Returns true when local status is kept only as history and should never change again.
     */
    private static Boolean isHistoricalFinalStatus(String status) {
        return status == 'Deleted'
            || status == 'FinalFailed';
    }

    /**
     * @description Calculates the next scheduled refresh timestamp including the safety buffer.
     */
    private static Datetime nextRefreshAt(Datetime baseTime, Decimal refreshEveryDays, String sandboxLicenseType) {
        return SandboxLicenseTypes.nextRefreshAt(baseTime, refreshEveryDays, sandboxLicenseType);
    }

    /**
     * @description Returns true while this pass may still perform mutating production callouts.
     */
    private Boolean hasMutationBudget() {
        return mutatingCalloutsUsed < maxMutatingCalloutsPerRun;
    }

    /**
     * @description Records one mutating production callout against the per-pass budget.
     */
    private void consumeMutationBudget() {
        mutatingCalloutsUsed++;
    }

    /**
     * @description Checks whether this reconciliation pass can reserve another local create slot.
     */
    private Boolean canReserveCapacitySlot(SandboxCapacityService.CapacityCheckResult capacityCheck, Boolean currentWaitingInstanceAlreadyCounts) {
        if (!capacityCheck.configured) {
            return true;
        }
        Integer availableSlots = capacityCheck.availableSlots == null ? 0 : capacityCheck.availableSlots;
        if (currentWaitingInstanceAlreadyCounts) {
            availableSlots++;
        }
        availableSlots -= reservedSlotsFor(capacityCheck.licenseType);
        return availableSlots > 0;
    }

    /**
     * @description Records one local capacity reservation for the current reconciliation pass.
     */
    private void reserveCapacitySlot(SandboxCapacityService.CapacityCheckResult capacityCheck) {
        if (!capacityCheck.configured) {
            return;
        }
        String key = normalizeLicenseType(capacityCheck.licenseType);
        capacitySlotsReservedThisRun.put(key, reservedSlotsFor(capacityCheck.licenseType) + 1);
    }

    /**
     * @description Returns reservations already made in this pass for one normalized license type.
     */
    private Integer reservedSlotsFor(String licenseType) {
        String key = normalizeLicenseType(licenseType);
        return capacitySlotsReservedThisRun.containsKey(key) ? capacitySlotsReservedThisRun.get(key) : 0;
    }

    /**
     * @description Returns the cutoff before which an Available sandbox counts as aged out, or null when disabled.
     */
    private static Datetime maxAgeCutoff(Decimal maxAgeDays) {
        if (maxAgeDays == null || maxAgeDays <= 0) {
            return null;
        }
        return System.now().addDays(-maxAgeDays.intValue());
    }

    /**
     * @description
     * Returns true when a currently-serving (Available) sandbox has passed its
     * template's Max Age Days. In-flight statuses (WaitingForCapacity,
     * CreateRequested, Creating) are never aged out - they haven't started
     * serving anyone yet, so there is nothing stale about them.
     */
    private static Boolean isAgedOut(Sandbox_Instance__c sandbox, Datetime freshnessCutoff) {
        return freshnessCutoff != null
            && sandbox.Status__c == 'Available'
            && sandbox.CreatedDate < freshnessCutoff;
    }

    /**
     * @description Returns true when a local status counts toward effective pool capacity.
     */
    private static Boolean isPoolCapacityStatus(String status) {
        return status == 'Available'
            || status == 'WaitingForCapacity'
            || status == 'CreateRequested'
            || status == 'Creating';
    }

    /**
     * @description Normalizes Tooling API license type labels to the package's capacity buckets.
     */
    private static String normalizeLicenseType(String licenseType) {
        return SandboxLicenseTypes.normalize(licenseType);
    }

    /**
     * @description Detects duplicate-name failures from an exception message.
     */
    private static Boolean isDuplicateSandboxNameError(Exception ex) {
        return ex != null && isDuplicateSandboxNameError(ex.getMessage());
    }

    /**
     * @description
     * Detects duplicate-name failures from a raw error string.
     *
     * Detection relies only on the locale-independent Salesforce errorCode, which
     * SandboxToolingApiClient includes in every production error message. Localized
     * message text (for example a German "doppelten Wert gefunden") is deliberately
     * not matched because the integration user's language must not change behavior.
     */
    private static Boolean isDuplicateSandboxNameError(String errorMessage) {
        return !String.isBlank(errorMessage) && errorMessage.toUpperCase().contains('DUPLICATE_VALUE');
    }

    /**
     * @description Finds the lowest-priority deletion candidate by oldest creation timestamp, then index.
     */
    private static Integer oldestSandboxIndex(List<Sandbox_Instance__c> sandboxes) {
        Integer oldestListIndex = 0;
        for (Integer i = 1; i < sandboxes.size(); i++) {
            if (sandboxes[i].CreatedDate < sandboxes[oldestListIndex].CreatedDate ||
                (sandboxes[i].CreatedDate == sandboxes[oldestListIndex].CreatedDate &&
                    sandboxes[i].Index__c > sandboxes[oldestListIndex].Index__c)) {
                oldestListIndex = i;
            }
        }
        return oldestListIndex;
    }

    /**
     * @description
     * Resolves the current production SandboxInfo from the pass-wide snapshot.
     *
     * Name lookup is authoritative because admins can manually delete and
     * recreate a sandbox under the same name, which changes the SandboxInfo id.
     * The stored id is only used as a fallback for short-lived Tooling API
     * visibility gaps immediately after a create call.
     */
    private static SandboxRemoteInfo remoteInfoFromSnapshot(
        Sandbox_Instance__c sandbox,
        RemoteStateSnapshot remoteState,
        Boolean allowStoredIdFallback
    ) {
        if (sandbox == null || remoteState == null) {
            return null;
        }
        if (!String.isBlank(sandbox.SandboxName__c)) {
            SandboxRemoteInfo byName = remoteState.sandboxByLowerName.get(sandbox.SandboxName__c.toLowerCase());
            if (byName != null) {
                return byName;
            }
        }
        if (allowStoredIdFallback == true
            && !String.isBlank(sandbox.SalesforceSandboxId__c)
            && remoteState.latestProcessBySandboxInfoId.containsKey(sandbox.SalesforceSandboxId__c)
        ) {
            SandboxRemoteInfo fallback = new SandboxRemoteInfo();
            fallback.sandboxInfoId = sandbox.SalesforceSandboxId__c;
            fallback.sandboxName = sandbox.SandboxName__c;
            return fallback;
        }
        return null;
    }

    /**
     * @description
     * Finds the smallest reusable three-digit pool index from 1 through 999.
     */
    private static Integer nextFreeIndex(Set<Integer> reservedIndices) {
        for (Integer i = 1; i <= 999; i++) {
            if (!reservedIndices.contains(i)) {
                return i;
            }
        }
        throw new SandboxManagerException('No free sandbox index remains for this template.');
    }

    /**
     * @description
     * Formats indices as 001..999 so a seven-character prefix still fits the
     * Salesforce ten-character sandbox-name limit.
     */
    private static String formatIndex(Integer indexValue) {
        if (indexValue < 10) {
            return '00' + String.valueOf(indexValue);
        }
        if (indexValue < 100) {
            return '0' + String.valueOf(indexValue);
        }
        return String.valueOf(indexValue);
    }

    /**
     * @description Returns the pending partial template update for an id, creating it when needed.
     */
    private static Sandbox_Template__c templateUpdate(Map<Id, Sandbox_Template__c> updatesById, Id templateId) {
        if (!updatesById.containsKey(templateId)) {
            updatesById.put(templateId, new Sandbox_Template__c(Id = templateId));
        }
        return updatesById.get(templateId);
    }
}