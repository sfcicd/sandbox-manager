/**
 * @description
 * Transaction-local bypass used by trusted package services.
 *
 * The Sandbox_Instance__c trigger blocks direct DML by normal users. Package
 * services enable this bypass only while they perform the controlled updates that
 * are part of claim, delete, and reconciliation flows.
 */
public with sharing class SandboxManagerDmlGuard {
    /**
     * @description
     * Custom Permission that authorizes exceptional manual maintenance of protected
     * pool records. It is granted by the Sandbox Manager Admin permission set. Using a
     * dedicated Custom Permission keeps administrative authority explicit instead of
     * inferring it from create access on configuration objects.
     */
    @TestVisible
    private static final String ADMIN_CUSTOM_PERMISSION = 'SandboxManagerAdmin';

    /**
     * @description Transaction-local flag that allows trusted package code to maintain protected records.
     */
    @TestVisible
    private static Boolean bypassEnabled = false;

    /**
     * @description Enables trusted package DML for the current transaction.
     */
    public static void enableBypass() {
        bypassEnabled = true;
    }

    /**
     * @description Disables trusted package DML for the current transaction.
     */
    public static void disableBypass() {
        bypassEnabled = false;
    }

    /**
     * @description Returns whether trusted package DML is currently enabled.
     */
    public static Boolean isBypassEnabled() {
        return bypassEnabled;
    }

    /**
     * @description
     * Returns whether the running user holds the Sandbox Manager Admin custom
     * permission and may therefore perform exceptional manual maintenance of
     * protected pool records.
     */
    public static Boolean canManuallyMaintainPoolRecords() {
        return isAdmin();
    }

    /**
     * @description Returns whether the running user holds the Sandbox Manager Admin custom permission.
     */
    public static Boolean isAdmin() {
        return FeatureManagement.checkPermission(ADMIN_CUSTOM_PERMISSION);
    }
}