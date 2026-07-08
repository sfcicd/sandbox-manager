/**
 * @description
 * DTO used by the production Tooling API adapter when it creates a sandbox clone.
 *
 * The releaseChannel value intentionally mirrors Sandbox_Template__c.ReleaseChannel__c.
 * SalesforceDefault omits the SandboxInfo.IsNonPreview field so Salesforce decides the
 * release channel. Preview and NonPreview send IsNonPreview explicitly. Setting a
 * specific release channel relies on the preview sandbox feature, which Salesforce
 * enables per org; when it is not enabled, the adapter surfaces an actionable error.
 */
public class SandboxCloneRequest {
    /**
     * @description Release-channel value that lets Salesforce choose preview or non-preview behavior.
     */
    public static final String RELEASE_CHANNEL_DEFAULT = 'SalesforceDefault';

    /**
     * @description Release-channel value that requests a preview sandbox clone.
     */
    public static final String RELEASE_CHANNEL_PREVIEW = 'Preview';

    /**
     * @description Release-channel value that requests a non-preview sandbox clone.
     */
    public static final String RELEASE_CHANNEL_NON_PREVIEW = 'NonPreview';

    /**
     * @description New production sandbox name to create.
     */
    @AuraEnabled public String newSandboxName { get; set; }

    /**
     * @description Existing production sandbox name used as the clone source.
     */
    @AuraEnabled public String sourceSandboxName { get; set; }

    /**
     * @description
     * Optional pre-resolved SandboxInfo id of the source sandbox.
     *
     * Callers that already hold the production sandbox inventory (such as the
     * reconciler) set this so the Tooling API adapter does not need an extra
     * findSandboxByName callout to look the source up again. When it is blank the
     * adapter resolves the source by name.
     */
    @AuraEnabled public String sourceSandboxInfoId { get; set; }

    /**
     * @description Description sent to Salesforce for the created SandboxInfo record.
     */
    @AuraEnabled public String description { get; set; }

    /**
     * @description Template release-channel value that controls optional IsNonPreview behavior.
     */
    @AuraEnabled public String releaseChannel { get; set; }

    /**
     * @description
     * Returns true only when the caller explicitly wants to control the Salesforce
     * release channel. In the default case we omit IsNonPreview completely and let
     * Salesforce choose the release channel for the new clone.
     */
    public Boolean shouldSendIsNonPreview() {
        return releaseChannel == RELEASE_CHANNEL_PREVIEW || releaseChannel == RELEASE_CHANNEL_NON_PREVIEW;
    }

    /**
     * @description
     * Converts the package-level release-channel value into the Tooling API boolean.
     * Null means "do not send the field".
     */
    public Boolean isNonPreviewValue() {
        if (releaseChannel == RELEASE_CHANNEL_NON_PREVIEW) {
            return true;
        }
        if (releaseChannel == RELEASE_CHANNEL_PREVIEW) {
            return false;
        }
        return null;
    }
}