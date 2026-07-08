/**
 * @description
 * Trigger guard for Sandbox_Instance__c.
 *
 * Developers must not claim or release sandboxes by editing records directly.
 * Direct edits would bypass claim limits, scheduler checks, and pool
 * replenishment. The service layer temporarily enables a bypass while it performs
 * controlled DML.
 */
public with sharing class SandboxInstanceTriggerHandler {
    /**
     * @description Validates direct inserts of sandbox instance records.
     */
    public static void beforeInsert(List<Sandbox_Instance__c> newRecords) {
        validateActiveSandboxNameUniqueness(newRecords, null);
        validateManualChange(newRecords);
    }

    /**
     * @description Validates direct updates of sandbox instance records.
     */
    public static void beforeUpdate(List<Sandbox_Instance__c> newRecords, Map<Id, Sandbox_Instance__c> oldRecordsById) {
        validateActiveSandboxNameUniqueness(newRecords, oldRecordsById);
        validateManualChange(newRecords);
    }

    /**
     * @description Validates direct deletes of sandbox instance records.
     */
    public static void beforeDelete(List<Sandbox_Instance__c> oldRecords) {
        validateManualChange(oldRecords);
    }

    /**
     * @description Blocks direct user DML on lifecycle records unless trusted package maintenance is active.
     */
    private static void validateManualChange(List<Sandbox_Instance__c> records) {
        if (SandboxManagerDmlGuard.isBypassEnabled() || SandboxManagerDmlGuard.canManuallyMaintainPoolRecords()) {
            return;
        }

        for (Sandbox_Instance__c record : records) {
            record.addError('Sandbox pool records cannot be changed directly. Use the Sandbox Manager CLI or app actions so claim limits and pool replenishment run correctly.');
        }
    }

    /**
     * @description
     * Keeps the currently managed sandbox namespace unique while preserving final
     * historical records. Salesforce field-level uniqueness cannot express
     * "unique unless this is no longer a current manager record", so the package
     * owns that rule here.
     */
    private static void validateActiveSandboxNameUniqueness(
        List<Sandbox_Instance__c> newRecords,
        Map<Id, Sandbox_Instance__c> oldRecordsById
    ) {
        Map<String, Sandbox_Instance__c> firstActiveRecordByName = new Map<String, Sandbox_Instance__c>();
        Set<String> activeNames = new Set<String>();
        Set<Id> currentRecordIds = new Set<Id>();

        for (Sandbox_Instance__c record : newRecords) {
            if (record.Id != null) {
                currentRecordIds.add(record.Id);
            }
            if (isHistoricalFinalStatus(record.Status__c) || String.isBlank(record.SandboxName__c)) {
                continue;
            }

            String normalizedName = record.SandboxName__c.trim().toLowerCase();
            if (firstActiveRecordByName.containsKey(normalizedName)) {
                record.SandboxName__c.addError('Sandbox Name must be unique across current sandbox instance records.');
                firstActiveRecordByName.get(normalizedName).SandboxName__c.addError('Sandbox Name must be unique across current sandbox instance records.');
            } else {
                firstActiveRecordByName.put(normalizedName, record);
                activeNames.add(record.SandboxName__c);
            }
        }

        if (activeNames.isEmpty()) {
            return;
        }

        for (Sandbox_Instance__c existing : [
            SELECT Id, SandboxName__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c IN :activeNames
            AND Status__c NOT IN ('Deleted', 'FinalFailed')
            AND Id NOT IN :currentRecordIds WITH SYSTEM_MODE]) {
            Sandbox_Instance__c conflictingRecord = firstActiveRecordByName.get(existing.SandboxName__c.toLowerCase());
            if (conflictingRecord != null) {
                conflictingRecord.SandboxName__c.addError('Sandbox Name is already used by another current sandbox instance record.');
            }
        }
    }

    /**
     * @description Returns true when a status is terminal history and no longer reserves a sandbox name.
     */
    private static Boolean isHistoricalFinalStatus(String status) {
        return status == 'Deleted'
            || status == 'FinalFailed';
    }
}