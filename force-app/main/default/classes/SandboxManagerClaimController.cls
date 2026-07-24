/**
 * @description
 * Apex controller for the Lightning Web Component that lets non-CLI users claim
 * sandboxes from the Salesforce UI.
 *
 * The controller deliberately delegates the actual claim to SandboxManagerService so
 * GUI and CLI users go through the same validation, audit, and replenishment path.
 */
public with sharing class SandboxManagerClaimController {
    /**
     * @description Picklist option shown by the GUI claim component.
     */
    public class TemplateOption {
        /**
         * @description User-facing template label including pool counts.
         */
        @AuraEnabled public String label { get; set; }

        /**
         * @description Template name submitted back to the claim service.
         */
        @AuraEnabled public String value { get; set; }

        /**
         * @description Count of immediately claimable sandboxes for the template.
         */
        @AuraEnabled public Integer availableCount { get; set; }

        /**
         * @description Count of reserved or creating sandboxes for the template.
         */
        @AuraEnabled public Integer creatingCount { get; set; }
    }

    /**
     * @description Returns active pool templates and their current claimable/create counts for the GUI.
     */
    @AuraEnabled(cacheable=true)
    public static List<TemplateOption> getTemplateOptions() {
        Map<Id, TemplateOption> optionsByTemplateId = new Map<Id, TemplateOption>();

        for (Sandbox_Template__c template : [
            SELECT Id, Name
            FROM Sandbox_Template__c
            WHERE Active__c = true
            AND ManagementMode__c = 'Pool'
            WITH SYSTEM_MODE ORDER BY Name ASC
        ]) {
            TemplateOption option = new TemplateOption();
            option.label = template.Name;
            option.value = template.Name;
            option.availableCount = 0;
            option.creatingCount = 0;
            optionsByTemplateId.put(template.Id, option);
        }

        for (AggregateResult result : [
            SELECT Template__c templateId, Status__c status, COUNT(Id) recordCount
            FROM Sandbox_Instance__c
            WHERE Template__c IN :optionsByTemplateId.keySet()
            AND Status__c IN ('Available', 'WaitingForCapacity', 'CreateRequested', 'Creating')
            WITH SYSTEM_MODE GROUP BY Template__c, Status__c
        ]) {
            Id templateId = (Id) result.get('templateId');
            String status = (String) result.get('status');
            Integer countValue = Integer.valueOf(String.valueOf(result.get('recordCount')));
            TemplateOption option = optionsByTemplateId.get(templateId);
            if (status == 'Available') {
                option.availableCount += countValue;
            } else {
                option.creatingCount += countValue;
            }
        }

        return optionsByTemplateId.values();
    }

    /**
     * @description Claims a sandbox from the GUI by delegating to the shared service-layer claim flow.
     */
    @AuraEnabled
    public static SandboxManagerService.SandboxResult claimSandbox(
        String templateName,
        String purpose,
        String description,
        Boolean force
    ) {
        SandboxManagerService.ClaimRequest request = new SandboxManagerService.ClaimRequest();
        request.templateName = templateName;
        request.purpose = purpose;
        request.description = description;
        request.force = force;
        return new SandboxManagerService().claim(request);
    }
}