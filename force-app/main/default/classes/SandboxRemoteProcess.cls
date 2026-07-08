/**
 * @description
 * Minimal representation of the latest production SandboxProcess record.
 *
 * SandboxProcess is used to decide whether a sandbox clone is still creating,
 * available, failed, deleting, or deleted.
 */
public class SandboxRemoteProcess {
    /**
     * @description Production Tooling API SandboxProcess id.
     */
    @AuraEnabled public String sandboxProcessId { get; set; }

    /**
     * @description Production SandboxInfo id associated with this process.
     */
    @AuraEnabled public String sandboxInfoId { get; set; }

    /**
     * @description Sandbox name reported by the production process record.
     */
    @AuraEnabled public String sandboxName { get; set; }

    /**
     * @description Language-neutral process status resolved from Tooling API database status values.
     */
    @AuraEnabled public String canonicalStatus { get; set; }

    /**
     * @description Display status returned by Tooling API, possibly localized by Salesforce.
     */
    @AuraEnabled public String status { get; set; }

    /**
     * @description Sandbox org id reported by Salesforce after the sandbox exists.
     */
    @AuraEnabled public String organizationId { get; set; }

    /**
     * @description Process start timestamp reported by Salesforce.
     */
    @AuraEnabled public Datetime startedAt { get; set; }

    /**
     * @description Process end timestamp reported by Salesforce.
     */
    @AuraEnabled public Datetime endedAt { get; set; }
}