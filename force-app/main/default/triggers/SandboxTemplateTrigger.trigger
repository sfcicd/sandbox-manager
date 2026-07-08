/**
 * @description Keeps production-synchronized template fields read-only for humans, protects template-owned history, and starts reconciliation when admins change template capacity or activation settings.
 */
trigger SandboxTemplateTrigger on Sandbox_Template__c (before insert, before update, before delete, after insert, after update) {
    if (Trigger.isBefore) {
        if (Trigger.isInsert) {
            SandboxTemplateTriggerHandler.beforeInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            SandboxTemplateTriggerHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
        } else if (Trigger.isDelete) {
            SandboxTemplateTriggerHandler.beforeDelete(Trigger.old);
        }
    } else if (Trigger.isAfter) {
        if (Trigger.isInsert || Trigger.isUpdate) {
            SandboxTemplateTriggerHandler.afterSave(Trigger.new, Trigger.isInsert ? null : Trigger.oldMap);
        }
    }
}