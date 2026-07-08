/**
 * @description Keeps scheduler timing editable while protecting package-owned health fields.
 */
trigger SandboxManagerControlTrigger on Sandbox_Manager_Control__c (before insert, before update, before delete) {
    if (Trigger.isBefore) {
        if (Trigger.isInsert) {
            SandboxManagerControlTriggerHandler.beforeInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            SandboxManagerControlTriggerHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
        } else if (Trigger.isDelete) {
            SandboxManagerControlTriggerHandler.beforeDelete(Trigger.old);
        }
    }
}