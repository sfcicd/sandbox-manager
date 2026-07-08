/**
 * @description
 * Small adapter boundary around the production org Tooling API.
 *
 * Business logic depends on this interface rather than raw HTTP. That keeps
 * reconciliation testable and isolates Salesforce API-version quirks, especially
 * around SandboxInfo.IsNonPreview.
 */
public interface SandboxProductionApi {
    /**
     * @description Finds a production sandbox by its Salesforce sandbox name.
     */
    SandboxRemoteInfo findSandboxByName(String sandboxName);

    /**
     * @description Returns the complete production sandbox inventory visible to the integration user.
     */
    List<SandboxRemoteInfo> listSandboxes();

    /**
     * @description Creates a new sandbox clone from the source sandbox described by the request.
     */
    SandboxRemoteInfo createClone(SandboxCloneRequest request);

    /**
     * @description
     * Requests a refresh for an existing production sandbox. Salesforce requires the
     * refresh payload to specify the clone source (or a license type), so the source
     * SandboxInfo id must be supplied.
     */
    void refreshSandbox(String sandboxInfoId, String sourceSandboxInfoId, Boolean autoActivate);

    /**
     * @description Returns the latest production SandboxProcess for one SandboxInfo id.
     */
    SandboxRemoteProcess getLatestProcess(String sandboxInfoId);

    /**
     * @description Returns the latest production SandboxProcess for each requested SandboxInfo id.
     */
    Map<String, SandboxRemoteProcess> getLatestProcessesBySandboxInfoId(Set<String> sandboxInfoIds);

    /**
     * @description Activates a refresh process that Salesforce left in Pending Activation.
     */
    void activateSandboxProcess(String sandboxProcessId);

    /**
     * @description Requests deletion of the production SandboxInfo record.
     */
    void deleteSandbox(String sandboxInfoId);
}