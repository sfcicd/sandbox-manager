/**
 * @description
 * Protects package-owned fields on the singleton Sandbox_Manager_Control__c record.
 *
 * Admins may tune scheduler timing, but scheduler health fields are written only
 * by package code so the control record remains a trustworthy system status
 * source. Package services enable SandboxManagerDmlGuard while writing status.
 */
public with sharing class SandboxManagerControlTriggerHandler {
    /**
     * @description Validates creation of the singleton control record by admins.
     */
    public static void beforeInsert(List<Sandbox_Manager_Control__c> newRecords) {
        if (SandboxManagerDmlGuard.isBypassEnabled()) {
            return;
        }
        for (Sandbox_Manager_Control__c control : newRecords) {
            if (control.Name != SandboxManagerControl.DEFAULT_RECORD_NAME) {
                control.Name.addError('Sandbox Manager Control Name must be Default.');
            }
            validateSystemFieldsAreBlank(control);
        }
    }

    /**
     * @description Prevents manual edits to scheduler health fields.
     */
    public static void beforeUpdate(List<Sandbox_Manager_Control__c> newRecords, Map<Id, Sandbox_Manager_Control__c> oldRecordsById) {
        if (SandboxManagerDmlGuard.isBypassEnabled()) {
            return;
        }
        for (Sandbox_Manager_Control__c control : newRecords) {
            Sandbox_Manager_Control__c oldControl = oldRecordsById.get(control.Id);
            if (control.Name != oldControl.Name) {
                control.Name.addError('Sandbox Manager Control Name cannot be changed.');
            }
            if (systemFieldsChanged(control, oldControl)) {
                control.addError('Scheduler status fields are maintained by Sandbox Manager and cannot be changed manually.');
            }
        }
    }

    /**
     * @description Prevents manual deletion of the singleton control record.
     */
    public static void beforeDelete(List<Sandbox_Manager_Control__c> oldRecords) {
        if (SandboxManagerDmlGuard.isBypassEnabled()) {
            return;
        }
        for (Sandbox_Manager_Control__c control : oldRecords) {
            control.addError('Sandbox Manager Control records cannot be deleted manually.');
        }
    }

    /**
     * @description Prevents users from setting scheduler health fields during initial control-record creation.
     */
    private static void validateSystemFieldsAreBlank(Sandbox_Manager_Control__c control) {
        if (control.LastRunStartedAt__c != null ||
            control.LastRunFinishedAt__c != null ||
            control.LastSuccessfulRunAt__c != null ||
            control.LastRunStatus__c != null ||
            (control.ConsecutiveFailureCount__c != null && control.ConsecutiveFailureCount__c != 0) ||
            control.LastErrorAt__c != null ||
            control.LastErrorMessage__c != null ||
            control.FailureAlertSent__c == true ||
            control.NextScheduledRunAt__c != null) {
            control.addError('Scheduler status fields are maintained by Sandbox Manager and cannot be set manually.');
        }
    }

    /**
     * @description Returns true when any scheduler-maintained health field was manually changed.
     */
    private static Boolean systemFieldsChanged(Sandbox_Manager_Control__c control, Sandbox_Manager_Control__c oldControl) {
        return control.LastRunStartedAt__c != oldControl.LastRunStartedAt__c ||
            control.LastRunFinishedAt__c != oldControl.LastRunFinishedAt__c ||
            control.LastSuccessfulRunAt__c != oldControl.LastSuccessfulRunAt__c ||
            control.LastRunStatus__c != oldControl.LastRunStatus__c ||
            control.ConsecutiveFailureCount__c != oldControl.ConsecutiveFailureCount__c ||
            control.LastErrorAt__c != oldControl.LastErrorAt__c ||
            control.LastErrorMessage__c != oldControl.LastErrorMessage__c ||
            control.FailureAlertSent__c != oldControl.FailureAlertSent__c ||
            control.NextScheduledRunAt__c != oldControl.NextScheduledRunAt__c;
    }
}