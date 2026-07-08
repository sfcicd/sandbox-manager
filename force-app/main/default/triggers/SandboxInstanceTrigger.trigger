/**
 * @description Prevents direct Sandbox Instance record manipulation from bypassing the package service layer.
 */
trigger SandboxInstanceTrigger on Sandbox_Instance__c (before insert, before update, before delete) {
    if (Trigger.isBefore) {
        if (Trigger.isInsert) {
            SandboxInstanceTriggerHandler.beforeInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            SandboxInstanceTriggerHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
        } else if (Trigger.isDelete) {
            SandboxInstanceTriggerHandler.beforeDelete(Trigger.old);
        }
    }
}