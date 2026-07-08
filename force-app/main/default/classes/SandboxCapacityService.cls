/**
 * @description
 * Centralizes sandbox-license capacity decisions.
 *
 * Salesforce exposes the LicenseType of existing sandboxes through SandboxInfo,
 * but org-specific purchased capacity is not reliably discoverable. Admins
 * configure capacity on the singleton Sandbox Manager Control record, and this
 * service compares that configured maximum against live production usage.
 */
public with sharing class SandboxCapacityService {
    /**
     * @description Production API adapter used to inspect production sandbox inventory.
     */
    private final SandboxProductionApi productionApi;

    /**
     * @description
     * Production sandbox inventory shared across one reconciliation pass.
     *
     * The reconciler loads the full production sandbox list once and injects it so
     * every per-template and per-clone capacity check reuses the same snapshot
     * instead of issuing its own listSandboxes() callout. When it is null the
     * service lazily loads (and caches) the inventory for the single check a
     * synchronous caller performs.
     */
    private List<SandboxRemoteInfo> injectedInventory;

    /**
     * @description Lazily loaded inventory used when no shared inventory was injected.
     */
    private List<SandboxRemoteInfo> lazyInventory;

    /**
     * @description Source sandboxes resolved from the injected inventory, keyed by lower-case name.
     */
    private Map<String, SandboxRemoteInfo> injectedInventoryByLowerName;

    /**
     * @description Capacity decision returned to claim and reconciliation flows.
     */
    public class CapacityCheckResult {
        /**
         * @description True when admins configured an org-wide entitlement for this license type.
         */
        @AuraEnabled public Boolean configured { get; set; }

        /**
         * @description True when one additional create request can be started without exceeding configured capacity.
         */
        @AuraEnabled public Boolean hasCapacity { get; set; }

        /**
         * @description Production SandboxInfo.LicenseType being checked.
         */
        @AuraEnabled public String licenseType { get; set; }

        /**
         * @description Configured org-wide maximum for the license type.
         */
        @AuraEnabled public Integer maxActiveSandboxes { get; set; }

        /**
         * @description Count of existing production sandboxes with the same normalized license type.
         */
        @AuraEnabled public Integer productionUsage { get; set; }

        /**
         * @description Local create reservations that do not yet have a production SandboxInfo id.
         */
        @AuraEnabled public Integer localPendingCreates { get; set; }

        /**
         * @description Remaining create slots after production usage and local reservations are subtracted.
         */
        @AuraEnabled public Integer availableSlots { get; set; }

        /**
         * @description User-readable explanation of the capacity decision.
         */
        @AuraEnabled public String message { get; set; }
    }

    /**
     * @description Creates a capacity service backed by the supplied production API adapter.
     */
    public SandboxCapacityService(SandboxProductionApi productionApi) {
        this.productionApi = productionApi;
    }

    /**
     * @description
     * Creates a capacity service that reuses a production sandbox inventory already
     * loaded by the caller, so capacity checks during one reconciliation pass do not
     * each issue their own listSandboxes() callout.
     */
    public SandboxCapacityService(SandboxProductionApi productionApi, List<SandboxRemoteInfo> sharedInventory) {
        this.productionApi = productionApi;
        this.injectedInventory = sharedInventory;
    }

    /**
     * @description
     * Resolves the template's source-sandbox LicenseType from production.
     *
     * This method intentionally performs no DML. Callers often need additional
     * production callouts after resolving the license type, and Apex does not allow
     * callouts after uncommitted work. Callers update SandboxLicenseType__c after
     * all production calls for the transaction are complete.
     */
    public String syncTemplateLicenseType(Sandbox_Template__c template) {
        SandboxRemoteInfo source = resolveSource(template.SourceSandboxName__c);
        if (source == null) {
            throw new SandboxManagerException('Source sandbox not found in production: ' + template.SourceSandboxName__c + '.');
        }
        if (String.isBlank(source.licenseType)) {
            throw new SandboxManagerException('Production did not return LicenseType for source sandbox ' + template.SourceSandboxName__c + '.');
        }
        return source.licenseType;
    }

    /**
     * @description
     * Checks whether one more sandbox of the template's LicenseType can be created.
     */
    public CapacityCheckResult checkCreateCapacity(Sandbox_Template__c template) {
        String licenseType = syncTemplateLicenseType(template);
        return checkCreateCapacity(licenseType);
    }

    /**
     * @description Checks whether one more sandbox of the supplied LicenseType can be created.
     */
    public CapacityCheckResult checkCreateCapacity(String licenseType) {
        CapacityCheckResult result = new CapacityCheckResult();
        result.licenseType = licenseType;
        result.configured = false;
        result.hasCapacity = true;
        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();

        Integer maxActiveSandboxes = settings.maxActiveSandboxesFor(licenseType);
        if (maxActiveSandboxes == null) {
            result.message = 'No sandbox license capacity is configured for LicenseType ' + licenseType + '. Capacity check skipped.';
            return result;
        }

        result.configured = true;
        result.maxActiveSandboxes = maxActiveSandboxes;
        result.productionUsage = countProductionUsage(licenseType);
        result.localPendingCreates = countLocalPendingCreatesWithoutRemoteId(licenseType);
        result.availableSlots = result.maxActiveSandboxes - result.productionUsage - result.localPendingCreates;
        result.hasCapacity = result.availableSlots > 0;

        if (result.hasCapacity) {
            result.message = 'Capacity is available for LicenseType ' + licenseType + '.';
        } else {
            result.message = 'No sandbox license capacity is currently available for LicenseType ' + licenseType + '.';
        }
        return result;
    }

    /**
     * @description Counts current production sandboxes that consume the requested license bucket.
     */
    private Integer countProductionUsage(String licenseType) {
        Integer countValue = 0;
        String normalizedLicenseType = normalizeLicenseType(licenseType);
        for (SandboxRemoteInfo sandbox : effectiveInventory()) {
            if (normalizeLicenseType(sandbox.licenseType) == normalizedLicenseType) {
                countValue++;
            }
        }
        return countValue;
    }

    /**
     * @description
     * Resolves the source sandbox, preferring the injected inventory snapshot and
     * falling back to a direct lookup only when the source is not in that snapshot.
     */
    private SandboxRemoteInfo resolveSource(String sourceSandboxName) {
        if (injectedInventory != null) {
            SandboxRemoteInfo fromInventory = inventoryByLowerName().get(
                String.isBlank(sourceSandboxName) ? null : sourceSandboxName.toLowerCase()
            );
            if (fromInventory != null) {
                return fromInventory;
            }
        }
        return productionApi.findSandboxByName(sourceSandboxName);
    }

    /**
     * @description Returns the shared inventory when injected, otherwise lazily loads and caches it once.
     */
    private List<SandboxRemoteInfo> effectiveInventory() {
        if (injectedInventory != null) {
            return injectedInventory;
        }
        if (lazyInventory == null) {
            lazyInventory = productionApi.listSandboxes();
        }
        return lazyInventory;
    }

    /**
     * @description Indexes the injected inventory by lower-case sandbox name for source lookups.
     */
    private Map<String, SandboxRemoteInfo> inventoryByLowerName() {
        if (injectedInventoryByLowerName == null) {
            injectedInventoryByLowerName = new Map<String, SandboxRemoteInfo>();
            for (SandboxRemoteInfo sandbox : injectedInventory) {
                if (!String.isBlank(sandbox.sandboxName)) {
                    injectedInventoryByLowerName.put(sandbox.sandboxName.toLowerCase(), sandbox);
                }
            }
        }
        return injectedInventoryByLowerName;
    }

    /**
     * @description Counts local create reservations that do not have a production SandboxInfo id yet.
     */
    private Integer countLocalPendingCreatesWithoutRemoteId(String licenseType) {
        return [
            SELECT COUNT()
            FROM Sandbox_Instance__c
            WHERE Template__r.SandboxLicenseType__c = :licenseType
            AND Status__c IN ('WaitingForCapacity', 'CreateRequested', 'Creating')
            AND SalesforceSandboxId__c = null WITH SYSTEM_MODE];
    }

    /**
     * @description Normalizes Tooling API license labels to the package's capacity buckets.
     */
    private static String normalizeLicenseType(String licenseType) {
        return SandboxLicenseTypes.normalize(licenseType);
    }
}