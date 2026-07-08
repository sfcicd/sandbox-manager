/**
 * @description
 * Minimal representation of a production SandboxInfo record returned by Tooling API.
 */
public class SandboxRemoteInfo {
    /**
     * @description Production Tooling API SandboxInfo id.
     */
    @AuraEnabled public String sandboxInfoId { get; set; }

    /**
     * @description Production sandbox name.
     */
    @AuraEnabled public String sandboxName { get; set; }

    /**
     * @description Source SandboxInfo id when Salesforce reports clone lineage.
     */
    @AuraEnabled public String sourceId { get; set; }

    /**
     * @description Production SandboxInfo.LicenseType used for capacity checks.
     */
    @AuraEnabled public String licenseType { get; set; }

    /**
     * @description Lightweight status label used for newly created local records.
     */
    @AuraEnabled public String status { get; set; }

    /**
     * @description Sandbox org id when Salesforce returns it for process tracking.
     */
    @AuraEnabled public String organizationId { get; set; }

    /**
     * @description Timestamp when Sandbox Manager mapped this remote record locally.
     */
    @AuraEnabled public Datetime lastSyncedAt { get; set; }
}