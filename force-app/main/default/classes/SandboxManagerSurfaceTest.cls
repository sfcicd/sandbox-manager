@IsTest
private class SandboxManagerSurfaceTest {
    @IsTest
    static void claimControllerListsTemplateOptionsWithCounts() {
        Sandbox_Template__c poolTemplate = poolTemplate('dev4x1', 2);
        Sandbox_Template__c scheduledTemplate = scheduledTemplate('beta');
        insert as system new List<Sandbox_Template__c>{ poolTemplate, scheduledTemplate };
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(poolTemplate.Id, 'dev4x1001', 1, 'Available'),
            instanceRecord(poolTemplate.Id, 'dev4x1002', 2, 'Creating'),
            instanceRecord(poolTemplate.Id, 'dev4x1003', 3, 'Claimed')
        });

        List<SandboxManagerClaimController.TemplateOption> options = SandboxManagerClaimController.getTemplateOptions();
        Map<String, SandboxManagerClaimController.TemplateOption> optionsByName =
            new Map<String, SandboxManagerClaimController.TemplateOption>();
        for (SandboxManagerClaimController.TemplateOption option : options) {
            optionsByName.put(option.value, option);
        }

        System.assertEquals(1, optionsByName.size());
        System.assertEquals('dev4x1', optionsByName.get('dev4x1').label);
        System.assertEquals(1, optionsByName.get('dev4x1').availableCount);
        System.assertEquals(1, optionsByName.get('dev4x1').creatingCount);
        System.assertEquals(false, optionsByName.containsKey('beta'));
    }

    @IsTest
    static void claimControllerDelegatesToServiceClaim() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 0);
        insert as system template;
        bypassInsert(instanceRecord(template.Id, 'dev4x1001', 1, 'Available'));

        SandboxManagerService.SandboxResult result =
            SandboxManagerClaimController.claimSandbox('dev4x1', 'ABC-123', 'UI claim', false);

        System.assertEquals('dev4x1001', result.sandboxName);
        System.assertEquals('Claimed', result.status);
        System.assertEquals('ABC-123', result.ticket);
        System.assertEquals('UI claim', result.description);
    }

    @IsTest
    static void restGetEndpointsReturnJsonPayloads() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 0);
        insert as system template;
        Sandbox_Instance__c claimed = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        claimed.ClaimedBy__c = UserInfo.getUserId();
        claimed.Ticket__c = 'ABC-123';
        claimed.LastKnownRemoteStatus__c = 'Completed';
        claimed.LastSyncAt__c = System.now();
        bypassInsert(claimed);

        RestResponse listResponse = executeGet('/services/apexrest/tro/sandbox-manager/v1/list', null, null);
        List<Object> listPayload = (List<Object>) JSON.deserializeUntyped(listResponse.responseBody.toString());
        System.assertEquals(1, listPayload.size());

        RestResponse mineResponse = executeGet('/services/apexrest/tro/sandbox-manager/v1/mine', null, null);
        List<Object> minePayload = (List<Object>) JSON.deserializeUntyped(mineResponse.responseBody.toString());
        System.assertEquals(1, minePayload.size());

        RestResponse statusResponse = executeGet('/services/apexrest/tro/sandbox-manager/v1/status', 'sandbox', 'dev4x1001');
        Map<String, Object> statusPayload = (Map<String, Object>) JSON.deserializeUntyped(statusResponse.responseBody.toString());
        System.assertEquals('dev4x1001', statusPayload.get('sandboxName'));
        System.assertEquals('Claimed', statusPayload.get('status'));
        System.assertEquals(false, statusPayload.get('ready'));
    }

    @IsTest
    static void restPostClaimDeleteAndErrorsReturnExpectedPayloads() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 0);
        insert as system template;
        bypassInsert(instanceRecord(template.Id, 'dev4x1001', 1, 'Available'));

        RestRequest claimRequest = request('/services/apexrest/tro/sandbox-manager/v1/claim', 'POST');
        claimRequest.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
            'templateName' => 'dev4x1',
            'ticket' => 'ABC-123',
            'description' => 'REST claim',
            'force' => false
        }));
        RestResponse claimResponse = executePost(claimRequest);
        Map<String, Object> claimPayload = (Map<String, Object>) JSON.deserializeUntyped(claimResponse.responseBody.toString());
        System.assertEquals('dev4x1001', claimPayload.get('sandboxName'));

        RestRequest deleteRequest = request('/services/apexrest/tro/sandbox-manager/v1/delete', 'POST');
        deleteRequest.requestBody = Blob.valueOf('{"sandboxName":"dev4x1001"}');
        RestResponse deleteResponse = executePost(deleteRequest);
        Map<String, Object> deletePayload = (Map<String, Object>) JSON.deserializeUntyped(deleteResponse.responseBody.toString());
        System.assertEquals('DeleteRequested', deletePayload.get('status'));

        RestRequest unsupportedRequest = request('/services/apexrest/tro/sandbox-manager/v1/unknown', 'POST');
        unsupportedRequest.requestBody = Blob.valueOf('{}');
        RestResponse errorResponse = executePost(unsupportedRequest);
        Map<String, Object> errorPayload = (Map<String, Object>) JSON.deserializeUntyped(errorResponse.responseBody.toString());
        System.assertEquals(400, errorResponse.statusCode);
        System.assert(String.valueOf(errorPayload.get('error')).contains('Unsupported POST action'));
    }

    @IsTest
    static void restUnexpectedFailuresReturnServerErrorStatus() {
        RestRequest malformedRequest = request('/services/apexrest/tro/sandbox-manager/v1/delete', 'POST');
        malformedRequest.requestBody = Blob.valueOf('this is not json');
        RestResponse errorResponse = executePost(malformedRequest);

        Map<String, Object> errorPayload = (Map<String, Object>) JSON.deserializeUntyped(errorResponse.responseBody.toString());
        System.assertEquals(500, errorResponse.statusCode);
        System.assertNotEquals(null, errorPayload.get('error'));
    }

    @IsTest
    static void restDeleteCanResolveUniqueCurrentUserTicket() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 0);
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        sandbox.ClaimedBy__c = UserInfo.getUserId();
        sandbox.Ticket__c = 'ABC-123';
        bypassInsert(sandbox);

        RestRequest deleteRequest = request('/services/apexrest/tro/sandbox-manager/v1/delete', 'POST');
        deleteRequest.requestBody = Blob.valueOf('{"ticket":"ABC-123"}');
        RestResponse deleteResponse = executePost(deleteRequest);
        Map<String, Object> deletePayload = (Map<String, Object>) JSON.deserializeUntyped(deleteResponse.responseBody.toString());

        System.assertEquals('dev4x1001', deletePayload.get('sandboxName'));
        System.assertEquals('DeleteRequested', deletePayload.get('status'));
    }

    @IsTest
    static void restDeletePrefersPurposeKeyOverLegacyTicketKey() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 0);
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        sandbox.ClaimedBy__c = UserInfo.getUserId();
        sandbox.Ticket__c = 'NEW-1';
        bypassInsert(sandbox);

        // "ticket" is a decoy that doesn't match any claim; "purpose" does, and
        // must win so pre-rename and post-rename callers can coexist.
        RestRequest deleteRequest = request('/services/apexrest/tro/sandbox-manager/v1/delete', 'POST');
        deleteRequest.requestBody = Blob.valueOf('{"ticket":"NO-MATCH","purpose":"NEW-1"}');
        RestResponse deleteResponse = executePost(deleteRequest);
        Map<String, Object> deletePayload = (Map<String, Object>) JSON.deserializeUntyped(deleteResponse.responseBody.toString());

        System.assertEquals('dev4x1001', deletePayload.get('sandboxName'));
        System.assertEquals('DeleteRequested', deletePayload.get('status'));
    }

    @IsTest
    static void restSchedulerActionsAndUnsupportedGetReturnExpectedPayloads() {
        RestResponse reconcileResponse = executePost(request('/services/apexrest/tro/sandbox-manager/v1/reconcile', 'POST'));
        Map<String, Object> reconcilePayload = (Map<String, Object>) JSON.deserializeUntyped(reconcileResponse.responseBody.toString());
        System.assertEquals('Scheduled', reconcilePayload.get('status'));

        RestResponse schedulerResponse = executePost(request('/services/apexrest/tro/sandbox-manager/v1/start-scheduler', 'POST'));
        Map<String, Object> schedulerPayload = (Map<String, Object>) JSON.deserializeUntyped(schedulerResponse.responseBody.toString());
        System.assertEquals('Scheduled', schedulerPayload.get('status'));

        RestResponse errorResponse = executeGet('/services/apexrest/tro/sandbox-manager/v1/unknown', null, null);
        Map<String, Object> errorPayload = (Map<String, Object>) JSON.deserializeUntyped(errorResponse.responseBody.toString());
        System.assertEquals(400, errorResponse.statusCode);
        System.assert(String.valueOf(errorPayload.get('error')).contains('Unsupported GET action'));
    }

    @IsTest
    static void serviceStatusHandlesTemplateSandboxAndMissingTargets() {
        Sandbox_Template__c template = scheduledTemplate('beta');
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'beta', 0, 'Available');
        sandbox.LastError__c = 'none';
        bypassInsert(sandbox);

        SandboxManagerService service = new SandboxManagerService();
        SandboxManagerService.SandboxResult byTemplate = service.status(null, 'beta');
        SandboxManagerService.SandboxResult byName = service.status('beta', null);
        SandboxManagerService.SandboxResult missing = service.status('missing', null);

        System.assertEquals(true, byTemplate.ready);
        System.assertEquals('beta', byTemplate.templateName);
        System.assertEquals(null, byTemplate.sandboxName);
        System.assertEquals('Available', byTemplate.status);
        System.assertEquals(1, byTemplate.availableCount);
        System.assertEquals(1, byTemplate.totalManagedCount);
        System.assertEquals('beta', byName.sandboxName);
        System.assertEquals('NotManaged', missing.status);
        System.assertEquals(false, missing.ready);

        try {
            service.status(null, null);
            System.assert(false, 'Expected missing status target to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('Sandbox name or template name is required'));
        }
    }

    @IsTest
    static void serviceStatusAggregatesTemplateSandboxCounts() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 2);
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(template.Id, 'dev4x1001', 1, 'Available'),
            instanceRecord(template.Id, 'dev4x1002', 2, 'Available'),
            instanceRecord(template.Id, 'dev4x1003', 3, 'Claimed'),
            instanceRecord(template.Id, 'dev4x1004', 4, 'WaitingForCapacity'),
            instanceRecord(template.Id, 'dev4x1005', 5, 'CreateRequested'),
            instanceRecord(template.Id, 'dev4x1006', 6, 'Creating'),
            instanceRecord(template.Id, 'dev4x1007', 7, 'RefreshRequested'),
            instanceRecord(template.Id, 'dev4x1008', 8, 'Refreshing'),
            instanceRecord(template.Id, 'dev4x1009', 9, 'ActivationPending'),
            instanceRecord(template.Id, 'dev4x1010', 10, 'DeleteRequested'),
            instanceRecord(template.Id, 'dev4x1011', 11, 'Deleting'),
            instanceRecord(template.Id, 'dev4x1012', 12, 'Failed'),
            instanceRecord(template.Id, 'dev4x1013', 13, 'Unknown'),
            instanceRecord(template.Id, 'dev4x1014', 14, 'Deleted'),
            instanceRecord(template.Id, 'dev4x1015', 15, 'FinalFailed')
        });

        SandboxManagerService.SandboxResult result = new SandboxManagerService().status(null, 'dev4x1');

        System.assertEquals('Available', result.status);
        System.assertEquals(true, result.ready);
        System.assertEquals('Pool', result.managementMode);
        System.assertEquals(2, result.availableCount);
        System.assertEquals(1, result.claimedCount);
        System.assertEquals(3, result.creatingCount);
        System.assertEquals(3, result.refreshingCount);
        System.assertEquals(2, result.deletingCount);
        System.assertEquals(1, result.failedCount);
        System.assertEquals(1, result.unknownCount);
        System.assertEquals(13, result.totalManagedCount);
    }

    @IsTest
    static void templateRollupsExposePoolHealth() {
        Sandbox_Template__c template = poolTemplate('dev4x1', 3);
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(template.Id, 'dev4x1001', 1, 'Available'),
            instanceRecord(template.Id, 'dev4x1002', 2, 'WaitingForCapacity'),
            instanceRecord(template.Id, 'dev4x1003', 3, 'Creating'),
            instanceRecord(template.Id, 'dev4x1004', 4, 'Claimed'),
            instanceRecord(template.Id, 'dev4x1005', 5, 'RefreshRequested'),
            instanceRecord(template.Id, 'dev4x1006', 6, 'Deleting'),
            instanceRecord(template.Id, 'dev4x1007', 7, 'Failed'),
            instanceRecord(template.Id, 'dev4x1008', 8, 'Deleted'),
            instanceRecord(template.Id, 'dev4x1009', 9, 'FinalFailed')
        });

        Sandbox_Template__c refreshedTemplate = [
            SELECT AvailableSandboxCount__c, ClaimedSandboxCount__c,
                   CreatingSandboxCount__c, RefreshingSandboxCount__c,
                   DeletingSandboxCount__c, FailedSandboxCount__c,
                   EffectivePoolCapacityCount__c, PoolCapacityDelta__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];

        System.assertEquals(1, refreshedTemplate.AvailableSandboxCount__c);
        System.assertEquals(1, refreshedTemplate.ClaimedSandboxCount__c);
        System.assertEquals(2, refreshedTemplate.CreatingSandboxCount__c);
        System.assertEquals(1, refreshedTemplate.RefreshingSandboxCount__c);
        System.assertEquals(1, refreshedTemplate.DeletingSandboxCount__c);
        System.assertEquals(1, refreshedTemplate.FailedSandboxCount__c);
        System.assertEquals(3, refreshedTemplate.EffectivePoolCapacityCount__c);
        System.assertEquals(0, refreshedTemplate.PoolCapacityDelta__c);
    }

    @IsTest
    static void schedulerEntryPointRecordsSuccessfulRunWhenNoWorkExists() {
        Test.startTest();
        new SandboxManagerScheduler().execute(null);
        Test.stopTest();

        Sandbox_Manager_Control__c control = [
            SELECT LastRunStatus__c, LastRunStartedAt__c, LastRunFinishedAt__c, LastSuccessfulRunAt__c
            FROM Sandbox_Manager_Control__c
            WHERE Name = :SandboxManagerControl.DEFAULT_RECORD_NAME
            WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('Success', control.LastRunStatus__c);
        System.assertNotEquals(null, control.LastRunStartedAt__c);
        System.assertNotEquals(null, control.LastRunFinishedAt__c);
        System.assertNotEquals(null, control.LastSuccessfulRunAt__c);
    }

    @IsTest
    static void schedulerEntryPointRecordsInstanceFailureWhenProductionCalloutFails() {
        insert as system poolTemplate('dev4x1', 1);

        Test.startTest();
        new SandboxManagerScheduler().execute(null);
        Test.stopTest();

        Sandbox_Manager_Control__c control = [
            SELECT LastRunStatus__c, LastErrorAt__c, LastErrorMessage__c, ConsecutiveFailureCount__c
            FROM Sandbox_Manager_Control__c
            WHERE Name = :SandboxManagerControl.DEFAULT_RECORD_NAME
            WITH SYSTEM_MODE LIMIT 1
        ];
        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastError__c
            FROM Sandbox_Instance__c
            WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('Success', control.LastRunStatus__c);
        System.assertEquals(0, control.ConsecutiveFailureCount__c);
        System.assertEquals(null, control.LastErrorAt__c);
        System.assertEquals(null, control.LastErrorMessage__c);
        System.assertEquals('WaitingForCapacity', sandbox.Status__c);
        System.assert(!String.isBlank(sandbox.LastError__c));
    }

    @IsTest
    static void remoteDtosExposeSettableFields() {
        SandboxRemoteInfo info = new SandboxRemoteInfo();
        info.sandboxInfoId = '0GQ000000000001';
        info.sandboxName = 'dev4x1';
        info.sourceId = '0GQ000000000000';
        info.licenseType = 'DEVELOPER';
        info.status = 'Available';
        info.organizationId = '00D000000000001';
        info.lastSyncedAt = System.now();

        SandboxRemoteProcess process = new SandboxRemoteProcess();
        process.sandboxProcessId = '0GR000000000001';
        process.sandboxInfoId = info.sandboxInfoId;
        process.sandboxName = info.sandboxName;
        process.canonicalStatus = 'Completed';
        process.status = 'Abgeschlossen';
        process.organizationId = info.organizationId;
        process.startedAt = System.now().addMinutes(-10);
        process.endedAt = System.now();

        System.assertEquals('0GQ000000000001', info.sandboxInfoId);
        System.assertEquals('Completed', process.canonicalStatus);
        System.assertEquals('Abgeschlossen', process.status);
    }

    private static RestResponse executeGet(String uri, String parameterName, String parameterValue) {
        RestRequest restRequest = request(uri, 'GET');
        if (parameterName != null) {
            restRequest.addParameter(parameterName, parameterValue);
        }
        RestContext.request = restRequest;
        RestContext.response = new RestResponse();
        SandboxManagerRestResource.doGet();
        return RestContext.response;
    }

    private static RestResponse executePost(RestRequest restRequest) {
        RestContext.request = restRequest;
        RestContext.response = new RestResponse();
        SandboxManagerRestResource.doPost();
        return RestContext.response;
    }

    private static RestRequest request(String uri, String method) {
        RestRequest restRequest = new RestRequest();
        restRequest.requestURI = uri;
        restRequest.httpMethod = method;
        return restRequest;
    }

    private static Sandbox_Template__c poolTemplate(String name, Integer desiredAvailableCount) {
        return new Sandbox_Template__c(
            Name = name,
            SourceSandboxName__c = name,
            CloneNamePrefix__c = name,
            DesiredAvailableCount__c = desiredAvailableCount,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'Pool',
            Active__c = true
        );
    }

    private static Sandbox_Template__c scheduledTemplate(String name) {
        return new Sandbox_Template__c(
            Name = name,
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = name,
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            Active__c = true
        );
    }

    private static Sandbox_Instance__c instanceRecord(Id templateId, String sandboxName, Integer indexValue, String status) {
        return new Sandbox_Instance__c(
            Template__c = templateId,
            SandboxName__c = sandboxName,
            Index__c = indexValue,
            Status__c = status
        );
    }
    private static void bypassInsert(Sandbox_Instance__c instance) {
        bypassInsert(new List<Sandbox_Instance__c>{ instance });
    }

    private static void bypassInsert(List<Sandbox_Instance__c> instances) {
        SandboxManagerDmlGuard.enableBypass();
        try {
            insert as system instances;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
    }
}
