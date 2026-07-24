/**
 * @description
 * Domain service for user-facing sandbox actions.
 *
 * All claim and delete flows should pass through this class, no matter whether
 * the caller is CLI, REST, LWC, or a future Salesforce action. Keeping the rules
 * here prevents GUI and automation paths from drifting apart.
 */
public with sharing class SandboxManagerService {
    /**
     * @description Production API adapter used by claim-time capacity checks and scheduler bootstrapping.
     */
    private final SandboxProductionApi productionApi;

    /**
     * @description
     * Memoizes the control record's Production My Domain for the duration of
     * this transaction so building login URLs for many rows (e.g. listPool())
     * costs one settings lookup instead of one per row.
     */
    private static String cachedProductionMyDomain;
    private static Boolean productionMyDomainLoaded = false;

    /**
     * @description Request payload used by REST, LWC, and tests for claim operations.
     */
    public class ClaimRequest {
        /**
         * @description Name of the active pool template to claim from.
         */
        @AuraEnabled public String templateName { get; set; }

        /**
         * @description
         * Legacy JSON property name for the purpose reference, kept so existing
         * REST callers deserializing `{"ticket": "..."}` keep working. Maps to
         * the Ticket__c field, whose API name can't be renamed post-release even
         * though its label is now "Purpose". Prefer `purpose` below for new code.
         */
        @AuraEnabled public String ticket { get; set; }

        /**
         * @description
         * Preferred purpose reference, matching the CLI's --purpose flag and the
         * field's "Purpose" label. When both this and `ticket` are supplied,
         * this one wins; see effectivePurpose().
         */
        @AuraEnabled public String purpose { get; set; }

        /**
         * @description Optional free-text claim description.
         */
        @AuraEnabled public String description { get; set; }

        /**
         * @description Allows a claim even when replacement pool capacity cannot currently be created.
         */
        @AuraEnabled public Boolean force { get; set; }

        /**
         * @description Resolves the purpose value regardless of which of `purpose`/`ticket` the caller populated.
         */
        public String effectivePurpose() {
            return String.isNotBlank(purpose) ? purpose : ticket;
        }
    }

    /**
     * @description Shared response DTO returned by REST, CLI, and LWC flows.
     */
    public class SandboxResult {
        /**
         * @description Local Sandbox_Instance__c id.
         */
        @AuraEnabled public Id sandboxInstanceId { get; set; }

        /**
         * @description Template name associated with the result.
         */
        @AuraEnabled public String templateName { get; set; }

        /**
         * @description Production sandbox name associated with the result.
         */
        @AuraEnabled public String sandboxName { get; set; }

        /**
         * @description
         * Direct sandbox login URL (https://<production-my-domain>--<sandbox
         * name>.sandbox.my.salesforce.com), or null when Production My Domain is
         * not configured on the control record.
         */
        @AuraEnabled public String loginUrl { get; set; }

        /**
         * @description Local lifecycle status or aggregate template status.
         */
        @AuraEnabled public String status { get; set; }

        /**
         * @description True when the sandbox or template aggregate is ready for use.
         */
        @AuraEnabled public Boolean ready { get; set; }

        /**
         * @description
         * Purpose reference associated with the current claim, under the legacy
         * JSON key name (see ClaimRequest.ticket). Mirrors `purpose` below.
         */
        @AuraEnabled public String ticket { get; set; }

        /**
         * @description Purpose reference associated with the current claim; the preferred field going forward.
         */
        @AuraEnabled public String purpose { get; set; }

        /**
         * @description Claim description associated with the current claim.
         */
        @AuraEnabled public String description { get; set; }

        /**
         * @description Display name of the user who claimed the sandbox.
         */
        @AuraEnabled public String claimedByName { get; set; }

        /**
         * @description Timestamp when the sandbox was claimed.
         */
        @AuraEnabled public Datetime claimedAt { get; set; }

        /**
         * @description Last production status observed by reconciliation.
         */
        @AuraEnabled public String lastKnownRemoteStatus { get; set; }

        /**
         * @description Last time reconciliation attempted to synchronize the sandbox.
         */
        @AuraEnabled public Datetime lastSyncAt { get; set; }

        /**
         * @description Most recent user-readable lifecycle error.
         */
        @AuraEnabled public String lastError { get; set; }

        /**
         * @description True when a claim was allowed with force despite capacity warnings.
         */
        @AuraEnabled public Boolean forced { get; set; }

        /**
         * @description Warning returned when a forced claim consumes pool reserve capacity.
         */
        @AuraEnabled public String capacityWarning { get; set; }

        /**
         * @description True when a repeated claim request returned the caller's existing ticket claim.
         */
        @AuraEnabled public Boolean alreadyClaimed { get; set; }

        /**
         * @description Template management mode for aggregate template status responses.
         */
        @AuraEnabled public String managementMode { get; set; }

        /**
         * @description Aggregate count of available instances for template status responses.
         */
        @AuraEnabled public Integer availableCount { get; set; }

        /**
         * @description Aggregate count of claimed instances for template status responses.
         */
        @AuraEnabled public Integer claimedCount { get; set; }

        /**
         * @description Aggregate count of planned instances for template status responses.
         */
        @AuraEnabled public Integer plannedCount { get; set; }

        /**
         * @description Aggregate count of create-capacity instances for template status responses.
         */
        @AuraEnabled public Integer creatingCount { get; set; }

        /**
         * @description Aggregate count of refresh or activation instances for template status responses.
         */
        @AuraEnabled public Integer refreshingCount { get; set; }

        /**
         * @description Aggregate count of deletion instances for template status responses.
         */
        @AuraEnabled public Integer deletingCount { get; set; }

        /**
         * @description Aggregate count of recoverable failed instances for template status responses.
         */
        @AuraEnabled public Integer failedCount { get; set; }

        /**
         * @description Aggregate count of instances with statuses not otherwise classified.
         */
        @AuraEnabled public Integer unknownCount { get; set; }

        /**
         * @description Total non-historical instances included in the aggregate response.
         */
        @AuraEnabled public Integer totalManagedCount { get; set; }
    }

    /**
     * @description Creates the service with the production Tooling API client.
     */
    public SandboxManagerService() {
        this(new SandboxToolingApiClient());
    }

    /**
     * @description Creates the service with a supplied production API adapter for tests.
     */
    @TestVisible
    private SandboxManagerService(SandboxProductionApi productionApi) {
        this.productionApi = productionApi;
    }

    /**
     * @description
     * Claims the most recently created available sandbox for a template.
     *
     * Freshest-first (not lowest-index) claiming keeps developers away from
     * sandboxes that are close to Salesforce's 30-day post-creation login
     * freeze and closer to the template's latest state. It also pairs with
     * MaxAgeDays__c-driven pool aging: reconciliation trims the *oldest*
     * unclaimed capacity first, so claims consuming from the fresh end and
     * aging trimming from the old end never compete for the same sandbox.
     *
     * The method enforces the per-user claim limit, locks the selected sandbox row
     * before updating it, and requests an immediate asynchronous reconciliation
     * when the claim makes a replacement clone necessary.
     */
    public SandboxResult claim(ClaimRequest request) {
        validateClaimRequest(request);

        List<Sandbox_Template__c> templates = [
            SELECT Id, Name, DefaultMaxClaimsPerUser__c, DesiredAvailableCount__c, SourceSandboxName__c,
                   SandboxLicenseType__c
            FROM Sandbox_Template__c
            WHERE Name = :request.templateName
            AND Active__c = true
            AND ManagementMode__c = 'Pool'
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (templates.isEmpty()) {
            throw new SandboxManagerException('Template ' + request.templateName + ' is not an active pool template and cannot be claimed.');
        }
        Sandbox_Template__c template = templates[0];

        Id currentUserId = UserInfo.getUserId();
        List<Sandbox_Instance__c> existingClaimsForTicket = [
            SELECT Id, SandboxName__c, Status__c, Ticket__c, ClaimDescription__c,
                   ClaimedAt__c, ClaimedBy__r.Name, LastKnownRemoteStatus__c,
                   LastSyncAt__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id
            AND ClaimedBy__c = :currentUserId
            AND Status__c = 'Claimed'
            AND Ticket__c = :request.effectivePurpose()
            WITH SYSTEM_MODE ORDER BY ClaimedAt__c ASC NULLS LAST, CreatedDate ASC
            LIMIT 1
        ];
        if (!existingClaimsForTicket.isEmpty()) {
            SandboxResult result = toResult(existingClaimsForTicket[0], template.Name);
            result.alreadyClaimed = true;
            return result;
        }

        // Cheap fast-fail before any production callout. The authoritative,
        // race-safe check runs again below after the template row is locked.
        enforceClaimLimit(currentUserId, template);

        Boolean forced = request.force == true;
        Boolean replenishmentRequired =
            claimRequiresReplenishment(template.Id, template.DesiredAvailableCount__c.intValue());
        SandboxCapacityService.CapacityCheckResult capacityCheck = null;
        String syncedLicenseType = null;
        if (replenishmentRequired) {
            SandboxCapacityService capacityService = new SandboxCapacityService(productionApi);
            capacityCheck = capacityService.checkCreateCapacity(template);
            syncedLicenseType = capacityCheck.licenseType;
            if (!capacityCheck.hasCapacity && !forced) {
                throw new SandboxManagerException(
                    capacityCheck.message +
                    ' Claim denied to protect the reserved pool. Use force if you intentionally want to consume existing pool capacity.'
                );
            }
        }

        // Serializes concurrent claims for this template. The lock is taken only
        // after all production callouts (a callout after a row lock would fail
        // with "uncommitted work pending"), and once it is acquired the claim
        // count below sees every claim committed by transactions that held the
        // lock before this one — closing the race in which two parallel claims
        // by the same user both pass the limit check.
        List<Sandbox_Template__c> lockedTemplate = [
            SELECT Id
            FROM Sandbox_Template__c
            WHERE Id = :template.Id
            WITH SYSTEM_MODE FOR UPDATE
        ];
        enforceClaimLimit(currentUserId, template);

        List<Sandbox_Instance__c> candidates = [
            SELECT Id
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id
            AND Status__c = 'Available'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Index__c ASC
            LIMIT 1
        ];
        if (candidates.isEmpty()) {
            throw new SandboxManagerException('No available sandbox exists for template ' + template.Name + '.');
        }

        Sandbox_Instance__c sandbox = [
            SELECT Id, SandboxName__c, Status__c
            FROM Sandbox_Instance__c
            WHERE Id = :candidates[0].Id
            WITH SYSTEM_MODE FOR UPDATE
        ];
        if (sandbox.Status__c != 'Available') {
            throw new SandboxManagerException('The selected sandbox was claimed by another user. Please retry.');
        }
        sandbox.Status__c = 'Claimed';
        sandbox.ClaimedBy__c = currentUserId;
        sandbox.ClaimedAt__c = System.now();
        sandbox.Ticket__c = request.effectivePurpose();
        sandbox.ClaimDescription__c = request.description;
        SandboxManagerDmlGuard.enableBypass();
        try {
            if (!String.isBlank(syncedLicenseType) && template.SandboxLicenseType__c != syncedLicenseType) {
                update as system new Sandbox_Template__c(
                    Id = template.Id,
                    SandboxLicenseType__c = syncedLicenseType
                );
            }
            update as system sandbox;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
        if (replenishmentRequired) {
            SandboxManagerScheduler.requestRunSoon();
        } else {
            SandboxManagerScheduler.ensureScheduled();
        }

        SandboxResult result = toResult(sandbox, template.Name);
        result.alreadyClaimed = false;
        result.forced = forced;
        if (forced && capacityCheck != null && !capacityCheck.hasCapacity) {
            result.capacityWarning = capacityCheck.message + ' The pool is now below target capacity until production capacity becomes available.';
        }
        return result;
    }

    /**
     * @description
     * Marks a claimed sandbox for deletion.
     *
     * The local state is moved to DeleteRequested and an immediate asynchronous
     * reconciliation is requested. The physical production delete can still happen
     * later because Salesforce may reject deletes shortly after creation; regular
     * reconciliation keeps retrying the Tooling API delete until it succeeds.
     */
    public SandboxResult requestDelete(String sandboxName) {
        if (String.isBlank(sandboxName)) {
            throw new SandboxManagerException('Sandbox name is required.');
        }

        List<Sandbox_Instance__c> sandboxes = [
            SELECT Id, Template__c, Template__r.Name, SandboxName__c, Status__c, ClaimedBy__c,
                   Ticket__c, ClaimDescription__c, ClaimedAt__c, ClaimedBy__r.Name
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = :sandboxName
            AND Status__c NOT IN ('Deleted', 'FinalFailed')
            WITH SYSTEM_MODE LIMIT 2
            FOR UPDATE
        ];
        if (sandboxes.isEmpty()) {
            throw new SandboxManagerException('Sandbox ' + sandboxName + ' is not managed by this pool.');
        }
        if (sandboxes.size() > 1) {
            throw new SandboxManagerException('Sandbox ' + sandboxName + ' has multiple active manager records. Please ask an administrator to repair the duplicate records.');
        }

        Sandbox_Instance__c sandbox = sandboxes[0];
        if (sandbox.Status__c != 'Claimed') {
            throw new SandboxManagerException('Only claimed sandboxes can be deleted. Current status: ' + sandbox.Status__c + '.');
        }
        if (sandbox.ClaimedBy__c != UserInfo.getUserId() && !hasAdminAccess()) {
            throw new SandboxManagerException('You can delete only sandboxes claimed by your user.');
        }

        sandbox.Status__c = 'DeleteRequested';
        sandbox.DeleteRequestedAt__c = System.now();
        SandboxManagerDmlGuard.enableBypass();
        try {
            update as system sandbox;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
        SandboxManagerScheduler.requestRunSoon();

        return toResult(sandbox, sandbox.Template__r.Name);
    }

    /**
     * @description
     * Resolves a delete request by purpose for the running user's active claims.
     *
     * Purpose-based deletion is intentionally user-scoped and requires exactly one
     * matching claimed sandbox. That prevents a broad or reused purpose value from
     * deleting another user's sandbox or choosing unpredictably between multiple
     * sandboxes owned by the same user.
     *
     * Named ...ByTicket (not ...ByPurpose) purely for historical reasons: this
     * method predates the Purpose relabeling and is public-but-not-global, so
     * renaming it carries no external compatibility risk - it just hasn't been
     * done. The parameter matches Ticket__c, whose API name is likewise frozen.
     */
    public SandboxResult requestDeleteByTicket(String purpose) {
        if (String.isBlank(purpose)) {
            throw new SandboxManagerException('Purpose is required.');
        }

        List<Sandbox_Instance__c> sandboxes = [
            SELECT Id, SandboxName__c
            FROM Sandbox_Instance__c
            WHERE Ticket__c = :purpose
            AND ClaimedBy__c = :UserInfo.getUserId()
            AND Status__c = 'Claimed'
            WITH SYSTEM_MODE ORDER BY ClaimedAt__c ASC NULLS LAST, CreatedDate ASC
            LIMIT 2
        ];
        if (sandboxes.isEmpty()) {
            throw new SandboxManagerException('No claimed sandbox for purpose ' + purpose + ' belongs to your user.');
        }
        if (sandboxes.size() > 1) {
            List<String> names = new List<String>();
            for (Sandbox_Instance__c sandbox : sandboxes) {
                names.add(sandbox.SandboxName__c);
            }
            throw new SandboxManagerException(
                'Purpose ' + purpose + ' matches multiple claimed sandboxes owned by your user: ' +
                String.join(names, ', ') +
                '. Delete by sandbox name instead.'
            );
        }
        return requestDelete(sandboxes[0].SandboxName__c);
    }

    /**
     * @description
     * Returns a lightweight operational view of all current managed sandboxes.
     * This is used by the CLI list command and can also support dashboards.
     */
    public List<SandboxResult> listPool() {
        SandboxManagerScheduler.ensureScheduled();
        List<SandboxResult> results = new List<SandboxResult>();
        for (Sandbox_Instance__c sandbox : [
            SELECT Id, SandboxName__c, Status__c, Ticket__c, ClaimDescription__c, ClaimedAt__c,
                   Template__r.Name, ClaimedBy__r.Name
            FROM Sandbox_Instance__c
            WHERE Status__c NOT IN ('Deleted', 'FinalFailed')
            WITH SYSTEM_MODE ORDER BY Template__r.Name ASC, Index__c ASC
            LIMIT 500
        ]) {
            results.add(toResult(sandbox, sandbox.Template__r.Name));
        }
        return results;
    }

    /**
     * @description
     * Returns sandboxes currently owned by the running user.
     * DeleteRequested and Deleting are included so users can see pending cleanup.
     */
    public List<SandboxResult> mine() {
        SandboxManagerScheduler.ensureScheduled();
        List<SandboxResult> results = new List<SandboxResult>();
        for (Sandbox_Instance__c sandbox : [
            SELECT Id, SandboxName__c, Status__c, Ticket__c, ClaimDescription__c, ClaimedAt__c,
                   Template__r.Name, ClaimedBy__r.Name
            FROM Sandbox_Instance__c
            WHERE ClaimedBy__c = :UserInfo.getUserId()
            AND Status__c IN ('Claimed', 'DeleteRequested', 'Deleting')
            WITH SYSTEM_MODE ORDER BY ClaimedAt__c DESC
            LIMIT 200
        ]) {
            results.add(toResult(sandbox, sandbox.Template__r.Name));
        }
        return results;
    }

    /**
     * @description
     * Returns a managed sandbox or template status for CI/CD guard commands.
     *
     * Concrete sandbox names return the lifecycle state for that one sandbox.
     * Template names return an aggregate view because a pool template can manage
     * many sandboxes and a random individual state such as Claimed would be
     * misleading as the status of the template itself.
     */
    public SandboxResult status(String sandboxName, String templateName) {
        SandboxManagerScheduler.ensureScheduled();
        if (!String.isBlank(sandboxName)) {
            List<Sandbox_Instance__c> sandboxes = [
                SELECT Id, SandboxName__c, Status__c, Ticket__c, ClaimDescription__c, ClaimedAt__c,
                       LastKnownRemoteStatus__c, LastSyncAt__c, LastError__c,
                       Template__r.Name, ClaimedBy__r.Name
                FROM Sandbox_Instance__c
                WHERE SandboxName__c = :sandboxName
                AND Status__c NOT IN ('Deleted', 'FinalFailed')
                WITH SYSTEM_MODE LIMIT 1
            ];
            if (sandboxes.isEmpty()) {
                SandboxResult result = new SandboxResult();
                result.sandboxName = sandboxName;
                result.status = 'NotManaged';
                result.ready = false;
                return result;
            }
            return toResult(sandboxes[0], sandboxes[0].Template__r.Name);
        } else if (!String.isBlank(templateName)) {
            return templateStatus(templateName);
        } else {
            throw new SandboxManagerException('Sandbox name or template name is required.');
        }
    }

    /**
     * @description Throws when the user already holds the maximum number of claims for the template.
     */
    private static void enforceClaimLimit(Id userId, Sandbox_Template__c template) {
        Integer maxClaims = getMaxClaimsForUser(userId, template);
        Integer currentClaims = [
            SELECT COUNT()
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id
            AND ClaimedBy__c = :userId
            AND Status__c = 'Claimed' WITH SYSTEM_MODE];
        if (currentClaims >= maxClaims) {
            throw new SandboxManagerException('Claim limit reached for template ' + template.Name + '.');
        }
    }

    /**
     * @description
     * Resolves the effective claim limit for one user/template pair.
     * A Sandbox_User_Limit__c override wins; otherwise the template default applies.
     */
    private static Integer getMaxClaimsForUser(Id userId, Sandbox_Template__c template) {
        List<Sandbox_User_Limit__c> overrides = [
            SELECT MaxClaims__c
            FROM Sandbox_User_Limit__c
            WHERE Developer__c = :userId AND Template__c = :template.Id
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (!overrides.isEmpty()) {
            return overrides[0].MaxClaims__c.intValue();
        }
        return template.DefaultMaxClaimsPerUser__c.intValue();
    }

    /**
     * @description
     * Determines whether claiming one available sandbox would require a replacement
     * create to keep the template at its desired capacity.
     */
    private static Boolean claimRequiresReplenishment(Id templateId, Integer desiredAvailableCount) {
        Integer effectiveAvailable = [
            SELECT COUNT()
            FROM Sandbox_Instance__c
            WHERE Template__c = :templateId
            AND Status__c IN ('Available', 'WaitingForCapacity', 'CreateRequested', 'Creating') WITH SYSTEM_MODE];
        return effectiveAvailable <= desiredAvailableCount;
    }

    /**
     * @description
     * Admin check used only for the exceptional delete-ownership override. Authority
     * comes from the Sandbox Manager Admin custom permission rather than create access
     * on configuration objects, so administrative power is explicit and auditable.
     */
    private static Boolean hasAdminAccess() {
        return SandboxManagerDmlGuard.isAdmin();
    }

    /**
     * @description
     * Builds an aggregate template view for CLI and REST status checks.
     *
     * A template is considered ready when at least one managed sandbox is locally
     * Available. The individual count fields expose the rest of the pool state so
     * callers can distinguish "nothing exists yet" from "creation is running" or
     * "records need admin attention".
     */
    private static SandboxResult templateStatus(String templateName) {
        List<Sandbox_Template__c> templates = [
            SELECT Id, Name, ManagementMode__c
            FROM Sandbox_Template__c
            WHERE Name = :templateName
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (templates.isEmpty()) {
            SandboxResult result = new SandboxResult();
            result.templateName = templateName;
            result.status = 'NotManaged';
            result.ready = false;
            initializeTemplateCounts(result);
            return result;
        }

        Sandbox_Template__c template = templates[0];
        SandboxResult result = new SandboxResult();
        result.templateName = template.Name;
        result.managementMode = template.ManagementMode__c;
        initializeTemplateCounts(result);

        for (AggregateResult aggregate : [
            SELECT Status__c localStatus, COUNT(Id) recordCount
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id
            AND Status__c NOT IN ('Deleted', 'FinalFailed')
            WITH SYSTEM_MODE GROUP BY Status__c
        ]) {
            addTemplateStatusCount(
                result,
                String.valueOf(aggregate.get('localStatus')),
                Integer.valueOf(String.valueOf(aggregate.get('recordCount')))
            );
        }

        result.ready = result.availableCount > 0;
        result.status = deriveTemplateStatus(result);
        return result;
    }

    /**
     * @description Initializes aggregate counters so serialized status responses always contain numeric zeros.
     */
    private static void initializeTemplateCounts(SandboxResult result) {
        result.availableCount = 0;
        result.claimedCount = 0;
        result.plannedCount = 0;
        result.creatingCount = 0;
        result.refreshingCount = 0;
        result.deletingCount = 0;
        result.failedCount = 0;
        result.unknownCount = 0;
        result.totalManagedCount = 0;
    }

    /**
     * @description Adds one grouped local status count into the matching aggregate status bucket.
     */
    private static void addTemplateStatusCount(SandboxResult result, String localStatus, Integer recordCount) {
        result.totalManagedCount += recordCount;
        if (localStatus == 'Available') {
            result.availableCount += recordCount;
        } else if (localStatus == 'Claimed') {
            result.claimedCount += recordCount;
        } else if (localStatus == 'Planned') {
            result.plannedCount += recordCount;
        } else if (localStatus == 'WaitingForCapacity' || localStatus == 'CreateRequested' || localStatus == 'Creating') {
            result.creatingCount += recordCount;
        } else if (localStatus == 'RefreshRequested' || localStatus == 'Refreshing' || localStatus == 'ActivationPending') {
            result.refreshingCount += recordCount;
        } else if (localStatus == 'DeleteRequested' || localStatus == 'Deleting') {
            result.deletingCount += recordCount;
        } else if (localStatus == 'Failed') {
            result.failedCount += recordCount;
        } else {
            result.unknownCount += recordCount;
        }
    }

    /**
     * @description Derives the human-facing aggregate status from counted instance buckets.
     */
    private static String deriveTemplateStatus(SandboxResult result) {
        if (result.availableCount > 0) {
            return 'Available';
        }
        if (result.failedCount > 0) {
            return 'NeedsAttention';
        }
        if ((result.plannedCount + result.creatingCount + result.refreshingCount + result.deletingCount) > 0) {
            return 'InProgress';
        }
        if (result.unknownCount > 0) {
            return 'Unknown';
        }
        return 'Unavailable';
    }

    /**
     * @description
     * Converts a Sandbox_Instance__c record into the shared response DTO used by
     * REST, CLI, and LWC. The method tolerates optional relationship fields.
     */
    private static SandboxResult toResult(Sandbox_Instance__c sandbox, String templateName) {
        SandboxResult result = new SandboxResult();
        result.sandboxInstanceId = sandbox.Id;
        result.templateName = templateName;
        result.sandboxName = sandbox.SandboxName__c;
        result.loginUrl = loginUrlFor(sandbox.SandboxName__c);
        result.status = sandbox.Status__c;
        result.ready = sandbox.Status__c == 'Available';
        result.ticket = sandbox.Ticket__c;
        result.purpose = sandbox.Ticket__c;
        result.description = sandbox.ClaimDescription__c;
        result.claimedAt = sandbox.ClaimedAt__c;
        // getPopulatedFieldsAsMap() keys are always the fully qualified (namespace-
        // prefixed) field API name, even for code compiled inside that same
        // namespace. Field/relationship tokens resolve to the same qualified name,
        // so describing them here keeps the containsKey() checks correct in both
        // the managed package and unmanaged/no-namespace contexts.
        Map<String, Object> populated = sandbox.getPopulatedFieldsAsMap();
        if (populated.containsKey(Sandbox_Instance__c.LastKnownRemoteStatus__c.getDescribe().getName())) {
            result.lastKnownRemoteStatus = sandbox.LastKnownRemoteStatus__c;
        }
        if (populated.containsKey(Sandbox_Instance__c.LastSyncAt__c.getDescribe().getName())) {
            result.lastSyncAt = sandbox.LastSyncAt__c;
        }
        if (populated.containsKey(Sandbox_Instance__c.LastError__c.getDescribe().getName())) {
            result.lastError = sandbox.LastError__c;
        }
        if (populated.containsKey(Sandbox_Instance__c.ClaimedBy__c.getDescribe().getRelationshipName()) && sandbox.ClaimedBy__r != null) {
            result.claimedByName = sandbox.ClaimedBy__r.Name;
        }
        return result;
    }

    /**
     * @description Builds a direct sandbox login URL, or null when Production My Domain is not configured.
     */
    private static String loginUrlFor(String sandboxName) {
        String myDomain = productionMyDomain();
        if (myDomain == null || String.isBlank(sandboxName)) {
            return null;
        }
        return 'https://' + myDomain + '--' + sandboxName + '.sandbox.my.salesforce.com';
    }

    /**
     * @description Loads and memoizes Production My Domain from the control record for this transaction.
     */
    private static String productionMyDomain() {
        if (!productionMyDomainLoaded) {
            cachedProductionMyDomain = SandboxManagerControl.getSettings().productionMyDomain;
            productionMyDomainLoaded = true;
        }
        return cachedProductionMyDomain;
    }

    /**
     * @description
     * Performs user-facing claim request validation before any row locks or DML.
     */
    private static void validateClaimRequest(ClaimRequest request) {
        if (request == null) {
            throw new SandboxManagerException('Claim request is required.');
        }
        if (String.isBlank(request.templateName)) {
            throw new SandboxManagerException('Template is required.');
        }
        if (String.isBlank(request.effectivePurpose())) {
            throw new SandboxManagerException('Purpose is required.');
        }
    }
}
