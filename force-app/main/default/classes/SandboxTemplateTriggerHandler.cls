/**
 * @description
 * Protects fields on Sandbox_Template__c whose changes would break pool identity.
 *
 * After a template has managed instances, source sandbox, prefix, and release
 * channel describe the template contract developers already rely on. Changing
 * them in place would make existing instance names and lifecycle state misleading,
 * so admins create a new template instead. Active, DesiredAvailableCount__c, and
 * DefaultMaxClaimsPerUser__c remain adjustable because they control lifecycle
 * and access policy.
 */
public with sharing class SandboxTemplateTriggerHandler {
    /**
     * @description Transaction-local guard so bulk template saves schedule at most one initial run.
     */
    private static Boolean schedulerEnsured = false;

    /**
     * @description Initializes and validates template records before insert.
     */
    public static void beforeInsert(List<Sandbox_Template__c> newRecords) {
        if (SandboxManagerDmlGuard.isBypassEnabled()) {
            return;
        }
        for (Sandbox_Template__c template : newRecords) {
            if (!String.isBlank(template.SandboxLicenseType__c)) {
                template.SandboxLicenseType__c.addError('Sandbox License Type is synchronized from production and cannot be set manually.');
            }
            validateUserManagedRefreshTimestampsOnInsert(template);
            validateRefreshIntervalAgainstLicenseType(template);
            initializeScheduledRefreshNextRun(template);
        }
        validateActiveUniqueness(newRecords, null);
    }

    /**
     * @description Protects immutable template identity fields and recalculates refresh timing before update.
     */
    public static void beforeUpdate(List<Sandbox_Template__c> newRecords, Map<Id, Sandbox_Template__c> oldRecordsById) {
        if (SandboxManagerDmlGuard.isBypassEnabled()) {
            return;
        }
        for (Sandbox_Template__c template : newRecords) {
            Sandbox_Template__c oldTemplate = oldRecordsById.get(template.Id);
            if (template.SandboxLicenseType__c != oldTemplate.SandboxLicenseType__c) {
                template.SandboxLicenseType__c.addError('Sandbox License Type is synchronized from production and cannot be changed manually.');
            }
            validateUserManagedRefreshTimestampsOnUpdate(template, oldTemplate);
            validateRefreshIntervalAgainstLicenseType(template);
            if (template.ManagementMode__c != oldTemplate.ManagementMode__c) {
                template.ManagementMode__c.addError('Management Mode cannot be changed after template creation. Create a new template instead.');
            }
            if (template.SourceSandboxName__c != oldTemplate.SourceSandboxName__c) {
                template.SourceSandboxName__c.addError('Source Sandbox Name cannot be changed after template creation. Create a new template instead.');
            }
            if (template.CloneNamePrefix__c != oldTemplate.CloneNamePrefix__c) {
                template.CloneNamePrefix__c.addError('Clone Name Prefix cannot be changed after template creation. Create a new template instead.');
            }
            if (template.ManagedSandboxName__c != oldTemplate.ManagedSandboxName__c) {
                template.ManagedSandboxName__c.addError('Managed Sandbox Name cannot be changed after template creation. Create a new template instead.');
            }
            if (template.ReleaseChannel__c != oldTemplate.ReleaseChannel__c) {
                template.ReleaseChannel__c.addError('Release Channel cannot be changed after template creation. Create a new template instead.');
            }
            recalculateScheduledRefreshNextRun(template, oldTemplate);
        }
        validateActiveUniqueness(newRecords, oldRecordsById);
    }

    /**
     * @description Prevents deleting templates because child instances contain lifecycle history.
     */
    public static void beforeDelete(List<Sandbox_Template__c> oldRecords) {
        if (SandboxManagerDmlGuard.isBypassEnabled()) {
            return;
        }
        for (Sandbox_Template__c template : oldRecords) {
            template.addError('Sandbox templates cannot be deleted because their child records contain sandbox lifecycle history. Deactivate the template instead.');
        }
    }

    /**
     * @description
     * Starts the reconciliation loop after admins create or materially change a
     * template. Inserted active templates need clones, DesiredAvailableCount__c
     * changes affect capacity, and deactivation should clean unused pool capacity.
     * The existing one-time scheduler run is pulled forward so production work
     * starts shortly after commit. One request per transaction is enough.
     */
    public static void afterSave(List<Sandbox_Template__c> newRecords, Map<Id, Sandbox_Template__c> oldRecordsById) {
        if (SandboxManagerDmlGuard.isBypassEnabled() || schedulerEnsured || !shouldEnsureScheduler(newRecords, oldRecordsById)) {
            return;
        }
        schedulerEnsured = true;
        SandboxManagerScheduler.requestRunSoon();
    }

    /**
     * @description Returns true when template changes should request prompt reconciliation.
     */
    private static Boolean shouldEnsureScheduler(List<Sandbox_Template__c> newRecords, Map<Id, Sandbox_Template__c> oldRecordsById) {
        if (oldRecordsById == null) {
            for (Sandbox_Template__c template : newRecords) {
                if (template.Active__c == true) {
                    return true;
                }
            }
            return false;
        }

        for (Sandbox_Template__c template : newRecords) {
            Sandbox_Template__c oldTemplate = oldRecordsById.get(template.Id);
            if (oldTemplate == null) {
                continue;
            }
            if (template.Active__c != oldTemplate.Active__c ||
                (template.Active__c == true && template.DesiredAvailableCount__c != oldTemplate.DesiredAvailableCount__c) ||
                (template.Active__c == true && template.NextRefreshAt__c != oldTemplate.NextRefreshAt__c) ||
                (template.Active__c == true && template.RefreshEveryDays__c != oldTemplate.RefreshEveryDays__c)) {
                return true;
            }
        }
        return false;
    }

    /**
     * @description
     * Prevents active templates from colliding with each other.
     *
     * CloneNamePrefix__c must be unique because generated sandbox names are
     * prefix + three-digit index. SourceSandboxName__c is also kept unique across
     * active templates so one production source sandbox has exactly one active
     * pool policy at a time. Inactive templates may keep historical values.
     */
    private static void validateActiveUniqueness(List<Sandbox_Template__c> newRecords, Map<Id, Sandbox_Template__c> oldRecordsById) {
        Map<String, Sandbox_Template__c> batchByPrefix = new Map<String, Sandbox_Template__c>();
        Map<String, Sandbox_Template__c> batchByManagedName = new Map<String, Sandbox_Template__c>();
        Set<String> prefixesToCheck = new Set<String>();
        Set<String> managedNamesToCheck = new Set<String>();
        Set<Id> recordIds = new Set<Id>();

        for (Sandbox_Template__c template : newRecords) {
            if (template.Id != null) {
                recordIds.add(template.Id);
            }
            if (template.Active__c != true) {
                continue;
            }

            if (template.ManagementMode__c == 'Pool') {
                String prefixKey = normalizeKey(template.CloneNamePrefix__c);
                if (String.isBlank(prefixKey)) {
                    continue;
                }
                if (batchByPrefix.containsKey(prefixKey)) {
                    template.CloneNamePrefix__c.addError('Clone Name Prefix must be unique across active templates.');
                    batchByPrefix.get(prefixKey).CloneNamePrefix__c.addError('Clone Name Prefix must be unique across active templates.');
                } else {
                    batchByPrefix.put(prefixKey, template);
                    prefixesToCheck.add(prefixKey);
                }
            } else if (template.ManagementMode__c == 'ScheduledRefresh') {
                String managedNameKey = normalizeKey(template.ManagedSandboxName__c);
                if (String.isBlank(managedNameKey)) {
                    continue;
                }
                if (batchByManagedName.containsKey(managedNameKey)) {
                    template.ManagedSandboxName__c.addError('Managed Sandbox Name must be unique across active scheduled refresh templates.');
                    batchByManagedName.get(managedNameKey).ManagedSandboxName__c.addError('Managed Sandbox Name must be unique across active scheduled refresh templates.');
                } else {
                    batchByManagedName.put(managedNameKey, template);
                    managedNamesToCheck.add(managedNameKey);
                }
            }
        }

        if (prefixesToCheck.isEmpty() && managedNamesToCheck.isEmpty()) {
            return;
        }

        for (Sandbox_Template__c existing : [
            SELECT Id, ManagementMode__c, CloneNamePrefix__c, ManagedSandboxName__c
            FROM Sandbox_Template__c
            WHERE Active__c = true
            AND Id NOT IN :recordIds
            AND (CloneNamePrefix__c IN :prefixesToCheck OR ManagedSandboxName__c IN :managedNamesToCheck) WITH SYSTEM_MODE]) {
            Sandbox_Template__c prefixConflict = batchByPrefix.get(normalizeKey(existing.CloneNamePrefix__c));
            if (existing.ManagementMode__c == 'Pool' && prefixConflict != null) {
                prefixConflict.CloneNamePrefix__c.addError('Clone Name Prefix is already used by another active template.');
            }

            Sandbox_Template__c managedNameConflict = batchByManagedName.get(normalizeKey(existing.ManagedSandboxName__c));
            if (existing.ManagementMode__c == 'ScheduledRefresh' && managedNameConflict != null) {
                managedNameConflict.ManagedSandboxName__c.addError('Managed Sandbox Name is already used by another active scheduled refresh template.');
            }
        }
    }

    /**
     * @description Normalizes text keys for case-insensitive uniqueness checks.
     */
    private static String normalizeKey(String value) {
        return String.isBlank(value) ? null : value.trim().toLowerCase();
    }

    /**
     * @description Initializes Next Refresh At when a scheduled-refresh template is first activated.
     */
    private static void initializeScheduledRefreshNextRun(Sandbox_Template__c template) {
        if (!isActiveScheduledRefresh(template)) {
            return;
        }
        template.NextRefreshAt__c = nextRefreshAt(refreshAnchor(template), template.RefreshEveryDays__c, template.SandboxLicenseType__c);
    }

    /**
     * @description Recalculates Next Refresh At when the configured refresh interval changes.
     */
    private static void recalculateScheduledRefreshNextRun(Sandbox_Template__c template, Sandbox_Template__c oldTemplate) {
        if (!isActiveScheduledRefresh(template)) {
            return;
        }

        Boolean intervalChanged = template.RefreshEveryDays__c != oldTemplate.RefreshEveryDays__c;
        Boolean activated = template.Active__c == true && oldTemplate.Active__c != true;
        if (!intervalChanged && !activated) {
            return;
        }

        template.NextRefreshAt__c = nextRefreshAt(refreshAnchor(template), template.RefreshEveryDays__c, template.SandboxLicenseType__c);
    }

    /**
     * @description Returns true when a template should use scheduled-refresh-only fields and rules.
     */
    private static Boolean isActiveScheduledRefresh(Sandbox_Template__c template) {
        return template.Active__c == true && template.ManagementMode__c == 'ScheduledRefresh';
    }

    /**
     * @description Selects the timestamp from which the next refresh should be calculated.
     */
    private static Datetime refreshAnchor(Sandbox_Template__c template) {
        if (template.LastRefreshCompletedAt__c != null) {
            return template.LastRefreshCompletedAt__c;
        }
        if (template.LastRefreshStartedAt__c != null) {
            return template.LastRefreshStartedAt__c;
        }
        return System.now();
    }

    /**
     * @description Blocks manual insert values for scheduler-maintained refresh timestamps.
     */
    private static void validateUserManagedRefreshTimestampsOnInsert(Sandbox_Template__c template) {
        if (template.LastRefreshStartedAt__c != null) {
            template.LastRefreshStartedAt__c.addError('Last Refresh Started At is maintained by Sandbox Manager and cannot be set manually.');
        }
        if (template.LastRefreshCompletedAt__c != null) {
            template.LastRefreshCompletedAt__c.addError('Last Refresh Completed At is maintained by Sandbox Manager and cannot be set manually.');
        }
    }

    /**
     * @description Blocks manual updates to scheduler-maintained refresh timestamps.
     */
    private static void validateUserManagedRefreshTimestampsOnUpdate(Sandbox_Template__c template, Sandbox_Template__c oldTemplate) {
        if (template.NextRefreshAt__c != oldTemplate.NextRefreshAt__c) {
            template.NextRefreshAt__c.addError('Next Refresh At is calculated automatically from the last refresh timestamp and Refresh Every Days.');
        }
        if (template.LastRefreshStartedAt__c != oldTemplate.LastRefreshStartedAt__c) {
            template.LastRefreshStartedAt__c.addError('Last Refresh Started At is maintained by Sandbox Manager and cannot be changed manually.');
        }
        if (template.LastRefreshCompletedAt__c != oldTemplate.LastRefreshCompletedAt__c) {
            template.LastRefreshCompletedAt__c.addError('Last Refresh Completed At is maintained by Sandbox Manager and cannot be changed manually.');
        }
    }

    /**
     * @description Validates configured refresh days against Salesforce license-family minimums.
     */
    private static void validateRefreshIntervalAgainstLicenseType(Sandbox_Template__c template) {
        if (template.ManagementMode__c != 'ScheduledRefresh' || template.RefreshEveryDays__c == null) {
            return;
        }

        Integer minimumDays = minimumRefreshIntervalDays(template.SandboxLicenseType__c);
        if (minimumDays == null || template.RefreshEveryDays__c >= minimumDays) {
            return;
        }

        template.RefreshEveryDays__c.addError(
            'Refresh Every Days must be at least ' + minimumDays +
            ' for sandbox license type ' + template.SandboxLicenseType__c + '.'
        );
    }

    /**
     * @description Calculates the next refresh timestamp including the safety buffer.
     */
    private static Datetime nextRefreshAt(Datetime baseTime, Decimal refreshEveryDays, String sandboxLicenseType) {
        return SandboxLicenseTypes.nextRefreshAt(baseTime, refreshEveryDays, sandboxLicenseType);
    }

    /**
     * @description Returns Salesforce's minimum refresh interval for a sandbox license family.
     */
    private static Integer minimumRefreshIntervalDays(String sandboxLicenseType) {
        return SandboxLicenseTypes.minimumRefreshIntervalDays(sandboxLicenseType);
    }
}
