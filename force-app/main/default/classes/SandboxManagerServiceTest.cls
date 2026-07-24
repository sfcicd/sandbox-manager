@IsTest
private class SandboxManagerServiceTest {
    @IsTest
    static void claimAssignsMostRecentlyCreatedAvailableSandbox() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c older = instanceRecord(template.Id, 'dev4x1001', 1, 'Available');
        Sandbox_Instance__c newer = instanceRecord(template.Id, 'dev4x1002', 2, 'Available');
        bypassInsert(new List<Sandbox_Instance__c>{ older, newer });
        // Two DML statements in the same test don't reliably get distinct
        // CreatedDate values, so set them explicitly instead of relying on
        // timing. dev4x1001 has the lower index but is older, so a lowest-index
        // selection would (wrongly) prefer it over dev4x1002.
        Test.setCreatedDate(older.Id, System.now().addDays(-1));
        Test.setCreatedDate(newer.Id, System.now());

        SandboxManagerService.ClaimRequest request = new SandboxManagerService.ClaimRequest();
        request.templateName = template.Name;
        request.ticket = 'ABC-123';
        request.description = 'Test claim';

        SandboxManagerService.SandboxResult result = new SandboxManagerService().claim(request);

        System.assertEquals('dev4x1002', result.sandboxName);
        System.assertEquals(false, result.alreadyClaimed);
        Sandbox_Instance__c claimed = [
            SELECT Status__c, ClaimedBy__c, Ticket__c, ClaimDescription__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1002'
            WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('Claimed', claimed.Status__c);
        System.assertEquals(UserInfo.getUserId(), claimed.ClaimedBy__c);
        System.assertEquals('ABC-123', claimed.Ticket__c);
        System.assertEquals('Test claim', claimed.ClaimDescription__c);
    }

    @IsTest
    static void claimAcceptsNewPurposeFieldAndPopulatesLegacyTicketToo() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(template.Id, 'dev4x1002', 2, 'Available'),
            instanceRecord(template.Id, 'dev4x1001', 1, 'Available')
        });

        SandboxManagerService.ClaimRequest request = new SandboxManagerService.ClaimRequest();
        request.templateName = template.Name;
        request.purpose = 'ABC-999';

        SandboxManagerService.SandboxResult result = new SandboxManagerService().claim(request);

        System.assertEquals('ABC-999', result.purpose);
        System.assertEquals('ABC-999', result.ticket);
        Sandbox_Instance__c claimed = [
            SELECT Ticket__c FROM Sandbox_Instance__c WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('ABC-999', claimed.Ticket__c);
    }

    @IsTest
    static void claimPrefersPurposeOverLegacyTicketWhenBothSupplied() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(template.Id, 'dev4x1002', 2, 'Available'),
            instanceRecord(template.Id, 'dev4x1001', 1, 'Available')
        });

        SandboxManagerService.ClaimRequest request = new SandboxManagerService.ClaimRequest();
        request.templateName = template.Name;
        request.ticket = 'LEGACY-1';
        request.purpose = 'NEW-1';

        SandboxManagerService.SandboxResult result = new SandboxManagerService().claim(request);

        System.assertEquals('NEW-1', result.purpose);
    }

    @IsTest
    static void claimEnforcesUserLimit() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed'),
            instanceRecord(template.Id, 'dev4x1002', 2, 'Available')
        });
        Sandbox_Instance__c claimed = [
            SELECT Id, ClaimedBy__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001'
            WITH SYSTEM_MODE LIMIT 1
        ];
        claimed.ClaimedBy__c = UserInfo.getUserId();
        bypassUpdate(new List<Sandbox_Instance__c>{ claimed });

        SandboxManagerService.ClaimRequest request = new SandboxManagerService.ClaimRequest();
        request.templateName = template.Name;
        request.ticket = 'ABC-124';

        try {
            new SandboxManagerService().claim(request);
            System.assert(false, 'Expected claim limit error.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('Claim limit reached'));
        }
    }

    @IsTest
    static void claimReturnsExistingSandboxForRepeatedTicketRequest() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed'),
            instanceRecord(template.Id, 'dev4x1002', 2, 'Available')
        });
        Sandbox_Instance__c claimed = [
            SELECT Id, ClaimedBy__c, Ticket__c, ClaimedAt__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001'
            WITH SYSTEM_MODE LIMIT 1
        ];
        claimed.ClaimedBy__c = UserInfo.getUserId();
        claimed.Ticket__c = 'ABC-123';
        claimed.ClaimedAt__c = System.now();
        bypassUpdate(new List<Sandbox_Instance__c>{ claimed });

        SandboxManagerService.ClaimRequest repeatedRequest = new SandboxManagerService.ClaimRequest();
        repeatedRequest.templateName = template.Name;
        repeatedRequest.ticket = 'ABC-123';

        SandboxManagerService.SandboxResult result = new SandboxManagerService().claim(repeatedRequest);

        System.assertEquals('dev4x1001', result.sandboxName);
        System.assertEquals('Claimed', result.status);
        System.assertEquals(true, result.alreadyClaimed);
        Id currentUserId = UserInfo.getUserId();
        System.assertEquals(1, [
            SELECT COUNT()
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id
            AND ClaimedBy__c = :currentUserId
            AND Status__c = 'Claimed' WITH SYSTEM_MODE]);
    }

    @IsTest
    static void claimRejectsScheduledRefreshTemplate() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            ManagementMode__c = 'ScheduledRefresh',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'qa1',
                Index__c = 0,
                Status__c = 'Available'
            )
        });

        SandboxManagerService.ClaimRequest request = new SandboxManagerService.ClaimRequest();
        request.templateName = template.Name;
        request.ticket = 'ABC-123';

        try {
            new SandboxManagerService().claim(request);
            System.assert(false, 'Expected scheduled refresh template claim to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('active pool template'), ex.getMessage());
        }
    }

    @IsTest
    static void statusPopulatesClaimedByNameAndSyncFields() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        sandbox.ClaimedBy__c = UserInfo.getUserId();
        sandbox.LastKnownRemoteStatus__c = 'Active';
        sandbox.LastSyncAt__c = System.now();
        bypassInsert(new List<Sandbox_Instance__c>{ sandbox });

        SandboxManagerService.SandboxResult result = new SandboxManagerService().status('dev4x1001', null);

        System.assertEquals(UserInfo.getName(), result.claimedByName);
        System.assertEquals('Active', result.lastKnownRemoteStatus);
        System.assertNotEquals(null, result.lastSyncAt);
    }

    @IsTest
    static void statusPopulatesLoginUrlWhenProductionMyDomainConfigured() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            ProductionMyDomain__c = 'my-domain'
        );
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Available');
        bypassInsert(new List<Sandbox_Instance__c>{ sandbox });

        SandboxManagerService.SandboxResult result = new SandboxManagerService().status('dev4x1001', null);

        System.assertEquals('https://my-domain--dev4x1001.sandbox.my.salesforce.com', result.loginUrl);
    }

    @IsTest
    static void statusLoginUrlIsNullWhenProductionMyDomainNotConfigured() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Available');
        bypassInsert(new List<Sandbox_Instance__c>{ sandbox });

        SandboxManagerService.SandboxResult result = new SandboxManagerService().status('dev4x1001', null);

        System.assertEquals(null, result.loginUrl);
    }

    @IsTest
    static void deleteMarksClaimedSandboxForDeletion() {
        Test.setMock(HttpCalloutMock.class, new DeleteReconcileMock());

        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        sandbox.ClaimedBy__c = UserInfo.getUserId();
        bypassInsert(new List<Sandbox_Instance__c>{ sandbox });

        SandboxManagerService.SandboxResult result = new SandboxManagerService().requestDelete('dev4x1001');

        Sandbox_Instance__c updated = [
            SELECT Status__c, DeleteRequestedAt__c
            FROM Sandbox_Instance__c
            WHERE Id = :sandbox.Id WITH SYSTEM_MODE];
        System.assertEquals('dev4x1001', result.sandboxName);
        System.assertEquals('DeleteRequested', result.status);
        System.assertEquals('DeleteRequested', updated.Status__c);
        System.assertNotEquals(null, updated.DeleteRequestedAt__c);
    }

    @IsTest
    static void deleteByTicketDeletesOnlyUniqueCurrentUserClaim() {
        Test.setMock(HttpCalloutMock.class, new DeleteReconcileMock());

        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c sandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        sandbox.ClaimedBy__c = UserInfo.getUserId();
        sandbox.Ticket__c = 'ABC-123';
        bypassInsert(new List<Sandbox_Instance__c>{ sandbox });

        SandboxManagerService.SandboxResult result = new SandboxManagerService().requestDeleteByTicket('ABC-123');

        System.assertEquals('dev4x1001', result.sandboxName);
        System.assertEquals('DeleteRequested', result.status);
        System.assertEquals('ABC-123', result.ticket);
    }

    @IsTest
    static void deleteByTicketRejectsMissingAndAmbiguousTickets() {
        Sandbox_Template__c template = templateRecord();
        insert as system template;
        Sandbox_Instance__c firstSandbox = instanceRecord(template.Id, 'dev4x1001', 1, 'Claimed');
        firstSandbox.ClaimedBy__c = UserInfo.getUserId();
        firstSandbox.Ticket__c = 'ABC-123';
        Sandbox_Instance__c secondSandbox = instanceRecord(template.Id, 'dev4x1002', 2, 'Claimed');
        secondSandbox.ClaimedBy__c = UserInfo.getUserId();
        secondSandbox.Ticket__c = 'ABC-123';
        bypassInsert(new List<Sandbox_Instance__c>{ firstSandbox, secondSandbox });

        try {
            new SandboxManagerService().requestDeleteByTicket('MISSING-1');
            System.assert(false, 'Expected missing ticket delete to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('belongs to your user'), ex.getMessage());
        }

        try {
            new SandboxManagerService().requestDeleteByTicket('ABC-123');
            System.assert(false, 'Expected ambiguous ticket delete to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('matches multiple claimed sandboxes'), ex.getMessage());
        }
    }

    private static Sandbox_Template__c templateRecord() {
        return new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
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

    /**
     * Seeds protected pool records the way the reconciler does in production: under
     * the trusted package bypass. Direct user DML on Sandbox_Instance__c is blocked
     * by the trigger guard unless the caller holds the Sandbox Manager Admin custom
     * permission, which the running test user intentionally does not.
     */
    private static void bypassInsert(List<Sandbox_Instance__c> instances) {
        SandboxManagerDmlGuard.enableBypass();
        try {
            insert as system instances;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
    }

    private static void bypassUpdate(List<Sandbox_Instance__c> instances) {
        SandboxManagerDmlGuard.enableBypass();
        try {
            update as system instances;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
    }

    /**
     * Provides realistic production responses for delete-focused service tests.
     *
     * Immediate scheduler requests are intentionally suppressed by the scheduler
     * during Apex tests, so these tests assert the committed DeleteRequested state
     * without starting an unrelated asynchronous reconciliation cycle.
     */
    private class DeleteReconcileMock implements HttpCalloutMock {
        private Integer managedSandboxLookups = 0;

        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setHeader('Content-Type', 'application/json');

            String endpoint = request.getEndpoint();
            if (request.getMethod() == 'DELETE') {
                response.setStatusCode(204);
                response.setBody('');
                return response;
            }

            if (request.getMethod() == 'POST') {
                response.setStatusCode(201);
                response.setBody('{"id":"0GR000000000002AAA","success":true,"errors":[]}');
                return response;
            }

            response.setStatusCode(200);
            if (endpoint.contains('dev4x1001')) {
                managedSandboxLookups++;
                response.setBody(managedSandboxLookups == 1
                    ? sandboxInfoQuery('0GR000000000001AAA', 'dev4x1001', '0GR000000000000AAA', 'Developer')
                    : emptyQuery()
                );
            } else if (endpoint.contains('dev4x1')) {
                response.setBody(sandboxInfoQuery('0GR000000000000AAA', 'dev4x1', null, 'Developer'));
            } else {
                response.setBody(emptyQuery());
            }
            return response;
        }

        private String sandboxInfoQuery(String sandboxInfoId, String sandboxName, String sourceId, String licenseType) {
            Map<String, Object> record = new Map<String, Object>{
                'Id' => sandboxInfoId,
                'SandboxName' => sandboxName,
                'SourceId' => sourceId,
                'LicenseType' => licenseType
            };
            return JSON.serialize(new Map<String, Object>{
                'totalSize' => 1,
                'done' => true,
                'records' => new List<Object>{ record }
            });
        }

        private String emptyQuery() {
            return '{"totalSize":0,"done":true,"records":[]}';
        }
    }
}
