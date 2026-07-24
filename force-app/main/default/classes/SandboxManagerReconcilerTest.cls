@IsTest
private class SandboxManagerReconcilerTest {
    @IsTest
    static void reconcileCreatesMissingCapacity() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Index__c, Status__c, SalesforceSandboxId__c
            FROM Sandbox_Instance__c
            WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('dev4x1001', sandbox.SandboxName__c);
        System.assertEquals(1, sandbox.Index__c);
        System.assertEquals('Creating', sandbox.Status__c);
        System.assertEquals('0GQ000000000001', sandbox.SalesforceSandboxId__c);
    }

    @IsTest
    static void reconcileCreatesFreshReplacementForAgedAvailableSandboxWithoutDeletingIt() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            MaxAgeDays__c = 25,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        Sandbox_Instance__c aged = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000001'
        );
        bypassInsert(new List<Sandbox_Instance__c>{ aged });
        Test.setCreatedDate(aged.Id, System.now().addDays(-30));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        // The aged sandbox is still fully available - the pool never has fewer
        // immediately-claimable sandboxes than desired just because one is old.
        Sandbox_Instance__c agedAfter = [SELECT Status__c FROM Sandbox_Instance__c WHERE Id = :aged.Id WITH SYSTEM_MODE];
        System.assertEquals('Available', agedAfter.Status__c);

        // A fresh replacement was requested as if the aged one didn't count.
        Sandbox_Instance__c replacement = [
            SELECT SandboxName__c, Index__c, Status__c
            FROM Sandbox_Instance__c
            WHERE Id != :aged.Id
            WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('dev4x1002', replacement.SandboxName__c);
        System.assertEquals('Creating', replacement.Status__c);
    }

    @IsTest
    static void reconcileRetiresAgedSandboxOnceFreshReplacementIsAvailable() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            MaxAgeDays__c = 25,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        Sandbox_Instance__c aged = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000001'
        );
        Sandbox_Instance__c fresh = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1002',
            Index__c = 2,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000002'
        );
        bypassInsert(new List<Sandbox_Instance__c>{ aged, fresh });
        Test.setCreatedDate(aged.Id, System.now().addDays(-30));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        // Total available capacity (2) now exceeds desired (1) since the fresh
        // replacement is up, so the existing oldest-first excess cleanup
        // retires the aged sandbox - never the other way around.
        Sandbox_Instance__c agedAfter = [
            SELECT Status__c, DeleteRequestedAt__c FROM Sandbox_Instance__c WHERE Id = :aged.Id WITH SYSTEM_MODE
        ];
        System.assertEquals('DeleteRequested', agedAfter.Status__c);
        System.assertNotEquals(null, agedAfter.DeleteRequestedAt__c);
        Sandbox_Instance__c freshAfter = [SELECT Status__c FROM Sandbox_Instance__c WHERE Id = :fresh.Id WITH SYSTEM_MODE];
        System.assertEquals('Available', freshAfter.Status__c);
    }

    @IsTest
    static void reconcileDoesNotTreatInFlightCapacityAsAgedOut() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            MaxAgeDays__c = 25,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        Sandbox_Instance__c oldButCreating = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Creating',
            SalesforceSandboxId__c = '0GQ000000000001',
            LastKnownRemoteStatus__c = 'Completed'
        );
        bypassInsert(new List<Sandbox_Instance__c>{ oldButCreating });
        Test.setCreatedDate(oldButCreating.Id, System.now().addDays(-30));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        // A record that hasn't started serving anyone yet is never "aged out",
        // no matter how old CreatedDate is, so no extra replacement is created.
        System.assertEquals(1, [SELECT COUNT() FROM Sandbox_Instance__c WITH SYSTEM_MODE]);
    }

    @IsTest
    static void reconcileDefersCreatesBeyondPerRunCalloutBudgetAndContinuesNextRun() {
        SandboxManagerReconciler.maxMutatingCalloutsPerRun = 1;
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 3,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM Sandbox_Instance__c WHERE Status__c = 'Creating' WITH SYSTEM_MODE]);
        List<Sandbox_Instance__c> deferred = [
            SELECT LastError__c
            FROM Sandbox_Instance__c
            WHERE Status__c = 'WaitingForCapacity' WITH SYSTEM_MODE];
        System.assertEquals(2, deferred.size());
        for (Sandbox_Instance__c sandbox : deferred) {
            System.assertEquals(SandboxManagerReconciler.MUTATION_BUDGET_MESSAGE, sandbox.LastError__c);
        }

        // The next pass has a fresh budget: it starts the two deferred
        // reservations and advances the completed create to Available.
        SandboxManagerReconciler.maxMutatingCalloutsPerRun = 20;
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();

        System.assertEquals(0, [SELECT COUNT() FROM Sandbox_Instance__c WHERE Status__c = 'WaitingForCapacity' WITH SYSTEM_MODE]);
        System.assertEquals(1, [SELECT COUNT() FROM Sandbox_Instance__c WHERE Status__c = 'Available' WITH SYSTEM_MODE]);
        System.assertEquals(2, [SELECT COUNT() FROM Sandbox_Instance__c WHERE Status__c = 'Creating' WITH SYSTEM_MODE]);
    }

    @IsTest
    static void reconcileCreatesNewSandboxRecordWhenDeletedHistoryUsesLowestFreeIndex() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 2,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        Sandbox_Instance__c available = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Available'
        );
        Sandbox_Instance__c deleted = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1002',
            Index__c = 2,
            Status__c = 'Deleted',
            SalesforceSandboxId__c = '0GQ000000000099',
            LastKnownRemoteStatus__c = 'Deleted',
            LastError__c = 'Old delete error.',
            DeleteRequestedAt__c = System.now().addDays(-1),
            ClaimedBy__c = UserInfo.getUserId(),
            ClaimedAt__c = System.now().addDays(-2),
            Ticket__c = 'OLD-123',
            ClaimDescription__c = 'Old claim'
        );
        bypassInsert(new List<Sandbox_Instance__c>{ available, deleted });

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        List<Sandbox_Instance__c> sandboxes = [
            SELECT Id, SandboxName__c, Index__c, Status__c, SalesforceSandboxId__c,
                   LastKnownRemoteStatus__c, LastError__c, DeleteRequestedAt__c,
                   ClaimedBy__c, ClaimedAt__c, Ticket__c, ClaimDescription__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id
            WITH SYSTEM_MODE ORDER BY Index__c ASC, Status__c ASC
        ];
        System.assertEquals(3, sandboxes.size());

        Sandbox_Instance__c deletedHistory;
        Sandbox_Instance__c newCurrentSandbox;
        for (Sandbox_Instance__c sandbox : sandboxes) {
            if (sandbox.SandboxName__c != 'dev4x1002') {
                continue;
            }
            if (sandbox.Id == deleted.Id) {
                deletedHistory = sandbox;
            } else {
                newCurrentSandbox = sandbox;
            }
        }

        System.assertNotEquals(null, deletedHistory);
        System.assertEquals(2, deletedHistory.Index__c);
        System.assertEquals('Deleted', deletedHistory.Status__c);
        System.assertEquals('0GQ000000000099', deletedHistory.SalesforceSandboxId__c);
        System.assertEquals('Deleted', deletedHistory.LastKnownRemoteStatus__c);
        System.assertEquals('Old delete error.', deletedHistory.LastError__c);
        System.assertEquals('OLD-123', deletedHistory.Ticket__c);
        System.assertEquals('Old claim', deletedHistory.ClaimDescription__c);

        System.assertNotEquals(null, newCurrentSandbox);
        System.assertEquals(2, newCurrentSandbox.Index__c);
        System.assertEquals('Creating', newCurrentSandbox.Status__c);
        System.assertEquals('0GQ000000000001', newCurrentSandbox.SalesforceSandboxId__c);
        System.assertEquals('CreateRequested', newCurrentSandbox.LastKnownRemoteStatus__c);
        System.assertEquals(null, newCurrentSandbox.LastError__c);
        System.assertEquals(null, newCurrentSandbox.DeleteRequestedAt__c);
        System.assertEquals(null, newCurrentSandbox.ClaimedBy__c);
        System.assertEquals(null, newCurrentSandbox.ClaimedAt__c);
        System.assertEquals(null, newCurrentSandbox.Ticket__c);
        System.assertEquals(null, newCurrentSandbox.ClaimDescription__c);
    }

    @IsTest
    static void reconcileDoesNotCountDuplicateNameFailuresAsPoolCapacity() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 2,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Available'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.duplicateCreateNames.add('dev4x1002');

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Map<String, Sandbox_Instance__c> sandboxesByName = new Map<String, Sandbox_Instance__c>();
        for (Sandbox_Instance__c sandbox : [
            SELECT SandboxName__c, Index__c, Status__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE]) {
            sandboxesByName.put(sandbox.SandboxName__c, sandbox);
        }
        System.assertEquals('Available', sandboxesByName.get('dev4x1001').Status__c);
        System.assertEquals('FinalFailed', sandboxesByName.get('dev4x1002').Status__c);
        System.assert(sandboxesByName.get('dev4x1002').LastError__c.contains('DUPLICATE_VALUE'));
        System.assertEquals('Creating', sandboxesByName.get('dev4x1003').Status__c);
    }

    @IsTest
    static void reconcileStoresWaitingInstanceWhenLicenseCapacityIsFull() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            DeveloperSandboxCapacity__c = 1
        );
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi(1)).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Index__c, Status__c, SalesforceSandboxId__c, LastError__c
            FROM Sandbox_Instance__c
            WITH SYSTEM_MODE LIMIT 1
        ];
        System.assertEquals('dev4x1001', sandbox.SandboxName__c);
        System.assertEquals(1, sandbox.Index__c);
        System.assertEquals('WaitingForCapacity', sandbox.Status__c);
        System.assertEquals(null, sandbox.SalesforceSandboxId__c);
        System.assert(sandbox.LastError__c.contains('No sandbox license capacity'));
    }

    @IsTest
    static void reconcileStartsWaitingInstanceWhenLicenseCapacityReturns() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            DeveloperSandboxCapacity__c = 1
        );
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            SandboxLicenseType__c = 'DEVELOPER',
            Active__c = true
        );
        SandboxManagerDmlGuard.enableBypass();
        try {
            insert as system template;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'WaitingForCapacity'
        ));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi(0)).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, SalesforceSandboxId__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Creating', sandbox.Status__c);
        System.assertEquals('0GQ000000000001', sandbox.SalesforceSandboxId__c);
        System.assertEquals('CreateRequested', sandbox.LastKnownRemoteStatus__c);
        System.assertEquals(null, sandbox.LastError__c);
    }

    @IsTest
    static void reconcileMarksCompletedSandboxAvailable() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Creating',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Available', sandbox.Status__c);
        System.assertEquals('Completed', sandbox.LastKnownRemoteStatus__c);
    }

    @IsTest
    static void reconcileTreatsLocalizedCompletedStatusAsAvailable() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Creating',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.processStatus = 'Abgeschlossen';
        productionApi.canonicalProcessStatus = 'Completed';

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Available', sandbox.Status__c);
        System.assertEquals('Abgeschlossen', sandbox.LastKnownRemoteStatus__c);
    }

    @IsTest
    static void reconcileMarksFailedRemoteProcessAsFailed() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Creating',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.processStatus = 'Copy Failed';
        productionApi.canonicalProcessStatus = 'Failed';

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Failed', sandbox.Status__c);
        System.assertEquals('Copy Failed', sandbox.LastKnownRemoteStatus__c);
        System.assert(sandbox.LastError__c.contains('Copy Failed'));
    }

    @IsTest
    static void reconcileRecoversFailedSandboxWhenRemoteProcessCompletes() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Failed',
            SalesforceSandboxId__c = '0GQ000000000001',
            LastError__c = 'Remote sandbox process ended with status Angehalten.'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.processStatus = 'Completed';
        productionApi.canonicalProcessStatus = 'Completed';

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Available', sandbox.Status__c);
        System.assertEquals('Completed', sandbox.LastKnownRemoteStatus__c);
        System.assertEquals(null, sandbox.LastError__c);
    }

    @IsTest
    static void reconcileMarksStableSandboxDeletedWhenMissingInProduction() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.missingSandboxNames.add('dev4x1001');

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, SalesforceSandboxId__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Deleted', sandbox.Status__c);
        System.assertEquals(null, sandbox.SalesforceSandboxId__c);
        System.assertEquals('Deleted', sandbox.LastKnownRemoteStatus__c);
        System.assert(sandbox.LastError__c.contains('no longer exists'));
    }

    @IsTest
    static void reconcileMarksDeletedRemoteProcessAsDeleted() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Creating',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.processStatus = 'Deleted';
        productionApi.canonicalProcessStatus = 'Deleted';

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Deleted', sandbox.Status__c);
        System.assertEquals('Deleted', sandbox.LastKnownRemoteStatus__c);
    }

    @IsTest
    static void reconcileStoresSuccessfulPollingOnInstanceOnly() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Creating',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c, LastSyncAt__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Available', sandbox.Status__c);
        System.assertEquals('Completed', sandbox.LastKnownRemoteStatus__c);
        System.assertNotEquals(null, sandbox.LastSyncAt__c);
    }

    @IsTest
    static void reconcileDeletesUnusedCapacityForInactiveTemplate() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = false
        );
        insert as system template;
        bypassInsert(new List<Sandbox_Instance__c>{
            new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'dev4x1001',
                Index__c = 1,
                Status__c = 'Available',
                SalesforceSandboxId__c = '0GQ000000000001'
            ),
            new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'dev4x1002',
                Index__c = 2,
                Status__c = 'Claimed',
                ClaimedBy__c = UserInfo.getUserId(),
                SalesforceSandboxId__c = '0GQ000000000002'
            )
        });

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        Map<String, Sandbox_Instance__c> sandboxesByName = new Map<String, Sandbox_Instance__c>();
        for (Sandbox_Instance__c sandbox : [
            SELECT SandboxName__c, Status__c, DeleteRequestedAt__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE]) {
            sandboxesByName.put(sandbox.SandboxName__c, sandbox);
        }
        System.assertEquals('DeleteRequested', sandboxesByName.get('dev4x1001').Status__c);
        System.assertNotEquals(null, sandboxesByName.get('dev4x1001').DeleteRequestedAt__c);
        System.assertEquals('Claimed', sandboxesByName.get('dev4x1002').Status__c);
    }

    @IsTest
    static void reconcileRetriesDeleteRequestedSandboxAndClearsPreviousError() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'DeleteRequested',
            SalesforceSandboxId__c = '0GQ000000000001',
            LastError__c = 'Previous delete attempt failed because the sandbox was too new.'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c, LastError__c, LastSyncAt__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals(true, productionApi.deleteCalled);
        System.assertEquals('0GQ000000000001', productionApi.lastDeletedSandboxInfoId);
        System.assertEquals('Deleting', sandbox.Status__c);
        System.assertEquals('Deleting', sandbox.LastKnownRemoteStatus__c);
        System.assertEquals(null, sandbox.LastError__c);
        System.assertNotEquals(null, sandbox.LastSyncAt__c);
    }

    @IsTest
    static void reconcileTrimsExcessAvailableCapacityWhenDesiredCountShrinks() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        Sandbox_Instance__c newerAvailable = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1002',
            Index__c = 2,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000002'
        );
        Sandbox_Instance__c olderAvailable = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000001'
        );
        Sandbox_Instance__c claimedSandbox = new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1003',
            Index__c = 3,
            Status__c = 'Claimed',
            ClaimedBy__c = UserInfo.getUserId(),
            SalesforceSandboxId__c = '0GQ000000000003'
        );
        bypassInsert(new List<Sandbox_Instance__c>{ newerAvailable, olderAvailable, claimedSandbox });
        Test.setCreatedDate(newerAvailable.Id, Datetime.newInstanceGmt(2026, 6, 3, 10, 0, 0));
        Test.setCreatedDate(olderAvailable.Id, Datetime.newInstanceGmt(2026, 6, 1, 10, 0, 0));
        Test.setCreatedDate(claimedSandbox.Id, Datetime.newInstanceGmt(2026, 5, 30, 10, 0, 0));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        Map<String, Sandbox_Instance__c> sandboxesByName = new Map<String, Sandbox_Instance__c>();
        for (Sandbox_Instance__c sandbox : [
            SELECT SandboxName__c, Status__c, DeleteRequestedAt__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE]) {
            sandboxesByName.put(sandbox.SandboxName__c, sandbox);
        }
        System.assertEquals('DeleteRequested', sandboxesByName.get('dev4x1001').Status__c);
        System.assertNotEquals(null, sandboxesByName.get('dev4x1001').DeleteRequestedAt__c);
        System.assertEquals('Available', sandboxesByName.get('dev4x1002').Status__c);
        System.assertEquals('Claimed', sandboxesByName.get('dev4x1003').Status__c);
    }

    @IsTest
    static void reconcileCreatesScheduledRefreshSingletonWhenMissing() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            AdoptExistingSandbox__c = true,
            Active__c = true
        );
        insert as system template;

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.existingSandboxNames.clear();
        productionApi.existingSandboxNames.add('dev4x1');

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Index__c, Status__c, SalesforceSandboxId__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('qa1', sandbox.SandboxName__c);
        System.assertEquals(0, sandbox.Index__c);
        System.assertEquals('Creating', sandbox.Status__c);
        System.assertEquals('0GQ000000000002', sandbox.SalesforceSandboxId__c);
    }

    @IsTest
    static void reconcileRecordsScheduledRefreshFailureWhenNoInstanceExists() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            AdoptExistingSandbox__c = true,
            Active__c = true
        );
        insert as system template;

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.throwOnFindSandboxByName = true;

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Index__c, Status__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('qa1', sandbox.SandboxName__c);
        System.assertEquals(0, sandbox.Index__c);
        System.assertEquals('Failed', sandbox.Status__c);
        System.assert(sandbox.LastError__c.contains('Production credential is not accessible'));
    }

    @IsTest
    static void reconcileRetriesFailedScheduledRefreshSingleton() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'qa1',
            Index__c = 0,
            Status__c = 'Failed',
            LastError__c = 'Previous production credential failure.'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.existingSandboxNames.clear();
        productionApi.existingSandboxNames.add('dev4x1');

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, SalesforceSandboxId__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('Creating', sandbox.Status__c);
        System.assertEquals('0GQ000000000002', sandbox.SalesforceSandboxId__c);
        System.assertEquals('CreateRequested', sandbox.LastKnownRemoteStatus__c);
        System.assertEquals(null, sandbox.LastError__c);
    }

    @IsTest
    static void reconcileRecordsPoolCapacityFailureAsWaitingInstance() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.throwOnCreateClone = true;

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Index__c, Status__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('dev4x1001', sandbox.SandboxName__c);
        System.assertEquals(1, sandbox.Index__c);
        System.assertEquals('WaitingForCapacity', sandbox.Status__c);
        System.assert(sandbox.LastError__c.contains('Production credential is not accessible'));
    }

    @IsTest
    static void reconcileAdoptsExistingScheduledRefreshSingleton() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            AdoptExistingSandbox__c = true,
            Active__c = true
        );
        insert as system template;

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.existingSandboxNames.add('qa1');

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Index__c, Status__c, SalesforceSandboxId__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        Sandbox_Template__c updatedTemplate = [
            SELECT NextRefreshAt__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('qa1', sandbox.SandboxName__c);
        System.assertEquals(0, sandbox.Index__c);
        System.assertEquals('Available', sandbox.Status__c);
        System.assertEquals('0GQ000000000001', sandbox.SalesforceSandboxId__c);
        System.assertNotEquals(null, updatedTemplate.NextRefreshAt__c);
    }

    @IsTest
    static void reconcileRequiresExplicitAdoptionForExistingScheduledRefreshSingleton() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            Active__c = true
        );
        insert as system template;

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.existingSandboxNames.add('qa1');

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT SandboxName__c, Status__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('qa1', sandbox.SandboxName__c);
        System.assertEquals('Failed', sandbox.Status__c);
        System.assert(sandbox.LastError__c.contains('Enable Adopt Existing Sandbox'));
    }

    @IsTest
    static void reconcileStartsScheduledRefreshWhenDue() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            Active__c = true
        );
        insert as system template;
        SandboxManagerDmlGuard.enableBypass();
        try {
            update as system new Sandbox_Template__c(
                Id = template.Id,
                NextRefreshAt__c = System.now().addMinutes(-5)
            );
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'qa1',
            Index__c = 0,
            Status__c = 'Available',
            SalesforceSandboxId__c = '0GQ000000000001'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        Sandbox_Template__c updatedTemplate = [
            SELECT LastRefreshStartedAt__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];
        System.assertEquals(true, productionApi.refreshCalled);
        System.assertEquals(true, productionApi.lastAutoActivate);
        System.assertEquals('Refreshing', sandbox.Status__c);
        System.assertEquals('RefreshRequested', sandbox.LastKnownRemoteStatus__c);
        System.assertNotEquals(null, updatedTemplate.LastRefreshStartedAt__c);
    }

    @IsTest
    static void reconcileActivatesScheduledRefreshWhenPendingActivation() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            AutoActivateRefresh__c = true,
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'qa1',
            Index__c = 0,
            Status__c = 'Refreshing',
            SalesforceSandboxId__c = '0GQ000000000002'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.processStatus = 'Pending Activation';
        productionApi.canonicalProcessStatus = 'ActivationPending';

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals(true, productionApi.activateCalled);
        System.assertEquals('0GR000000000001', productionApi.lastActivatedSandboxProcessId);
        System.assertEquals('ActivationPending', sandbox.Status__c);
        System.assertEquals('Pending Activation', sandbox.LastKnownRemoteStatus__c);
        System.assertEquals(null, sandbox.LastError__c);
    }

    @IsTest
    static void reconcileClearsClaimsFromScheduledRefreshSandbox() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'qa-single',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = 'qa1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            NextRefreshAt__c = System.now().addDays(1),
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'ScheduledRefresh',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'qa1',
            Index__c = 0,
            Status__c = 'Claimed',
            SalesforceSandboxId__c = '0GQ000000000002',
            ClaimedBy__c = UserInfo.getUserId(),
            ClaimedAt__c = System.now(),
            Ticket__c = 'ABC-123',
            ClaimDescription__c = 'Invalid historical claim'
        ));

        Test.startTest();
        new SandboxManagerReconciler(new FakeProductionApi()).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, ClaimedBy__c, ClaimedAt__c, Ticket__c, ClaimDescription__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE Template__c = :template.Id WITH SYSTEM_MODE];
        System.assertEquals('Available', sandbox.Status__c);
        System.assertEquals(null, sandbox.ClaimedBy__c);
        System.assertEquals(null, sandbox.ClaimedAt__c);
        System.assertEquals(null, sandbox.Ticket__c);
        System.assertEquals(null, sandbox.ClaimDescription__c);
        System.assert(sandbox.LastError__c.contains('scheduled refresh sandboxes cannot be claimed'));
    }

    @IsTest
    static void reconcileKeepsClaimWhenRemoteRefreshIsInProgress() {
        Sandbox_Template__c template = new Sandbox_Template__c(
            Name = 'dev4x1',
            SourceSandboxName__c = 'dev4x1',
            CloneNamePrefix__c = 'dev4x1',
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = true
        );
        insert as system template;
        bypassInsert(new Sandbox_Instance__c(
            Template__c = template.Id,
            SandboxName__c = 'dev4x1001',
            Index__c = 1,
            Status__c = 'Claimed',
            SalesforceSandboxId__c = '0GQ000000000001',
            ClaimedBy__c = UserInfo.getUserId(),
            ClaimedAt__c = System.now(),
            Ticket__c = 'ABC-123'
        ));

        FakeProductionApi productionApi = new FakeProductionApi();
        productionApi.processStatus = 'Aktualisierung laeuft';
        productionApi.canonicalProcessStatus = 'InProgress';

        Test.startTest();
        new SandboxManagerReconciler(productionApi).reconcileAllTemplates();
        Test.stopTest();

        Sandbox_Instance__c sandbox = [
            SELECT Status__c, LastKnownRemoteStatus__c, LastError__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001' WITH SYSTEM_MODE];
        System.assertEquals('Claimed', sandbox.Status__c);
        System.assertEquals('Aktualisierung laeuft', sandbox.LastKnownRemoteStatus__c);
        System.assert(sandbox.LastError__c.contains('currently in progress'));
    }

    private class FakeProductionApi implements SandboxProductionApi {
        private Integer developerSandboxCount;
        private Boolean includeDefaultListedSandboxes = true;
        public String processStatus = 'Completed';
        public String canonicalProcessStatus = 'Completed';
        public Set<String> existingSandboxNames = new Set<String>{ 'dev4x1', 'qa1' };
        public Set<String> missingSandboxNames = new Set<String>();
        public Boolean refreshCalled = false;
        public Boolean lastAutoActivate;
        public Boolean activateCalled = false;
        public String lastActivatedSandboxProcessId;
        public Boolean throwOnFindSandboxByName = false;
        public Boolean throwOnCreateClone = false;
        public Boolean deleteCalled = false;
        public String lastDeletedSandboxInfoId;
        public Set<String> duplicateCreateNames = new Set<String>();

        FakeProductionApi() {
            this(0);
            this.includeDefaultListedSandboxes = true;
        }

        FakeProductionApi(Integer developerSandboxCount) {
            this.developerSandboxCount = developerSandboxCount;
            this.includeDefaultListedSandboxes = false;
        }

        public SandboxRemoteInfo findSandboxByName(String sandboxName) {
            if (throwOnFindSandboxByName) {
                throw new SandboxManagerException('Production credential is not accessible.');
            }
            if (missingSandboxNames.contains(sandboxName)) {
                return null;
            }
            if (!existingSandboxNames.contains(sandboxName)
                && !sandboxName.startsWith('dev4x1')
            ) {
                return null;
            }
            SandboxRemoteInfo info = new SandboxRemoteInfo();
            info.sandboxInfoId = '0GQ000000000001';
            info.sandboxName = sandboxName;
            info.licenseType = 'DEVELOPER';
            return info;
        }

        public List<SandboxRemoteInfo> listSandboxes() {
            List<SandboxRemoteInfo> sandboxes = new List<SandboxRemoteInfo>();
            if (includeDefaultListedSandboxes) {
                for (String sandboxName : existingSandboxNames) {
                    if (!missingSandboxNames.contains(sandboxName)) {
                        sandboxes.add(remoteInfo(sandboxName));
                    }
                }
                for (Integer index = 1; index <= 5; index++) {
                    String indexText = String.valueOf(index);
                    while (indexText.length() < 3) {
                        indexText = '0' + indexText;
                    }
                    String sandboxName = 'dev4x1' + indexText;
                    if (!missingSandboxNames.contains(sandboxName)) {
                        sandboxes.add(remoteInfo(sandboxName));
                    }
                }
            }
            for (Integer i = 0; i < developerSandboxCount; i++) {
                sandboxes.add(remoteInfo('dev' + i));
            }
            return sandboxes;
        }

        private SandboxRemoteInfo remoteInfo(String sandboxName) {
            SandboxRemoteInfo info = new SandboxRemoteInfo();
            info.sandboxInfoId = sandboxName == 'qa1' ? '0GQ000000000002' : '0GQ000000000001';
            info.sandboxName = sandboxName;
            info.licenseType = 'DEVELOPER';
            return info;
        }

        public SandboxRemoteInfo createClone(SandboxCloneRequest request) {
            if (throwOnCreateClone) {
                throw new SandboxManagerException('Production credential is not accessible.');
            }
            if (duplicateCreateNames.contains(request.newSandboxName)) {
                throw new SandboxManagerException('Production Tooling API call failed: HTTP 400 [{"message":"duplicate value found","errorCode":"DUPLICATE_VALUE"}]');
            }
            SandboxRemoteInfo info = new SandboxRemoteInfo();
            info.sandboxInfoId = request.newSandboxName == 'qa1' ? '0GQ000000000002' : '0GQ000000000001';
            info.sandboxName = request.newSandboxName;
            info.licenseType = 'DEVELOPER';
            info.status = 'CreateRequested';
            return info;
        }

        public String lastRefreshSourceSandboxInfoId;

        public void refreshSandbox(String sandboxInfoId, String sourceSandboxInfoId, Boolean autoActivate) {
            refreshCalled = true;
            lastAutoActivate = autoActivate;
            lastRefreshSourceSandboxInfoId = sourceSandboxInfoId;
        }

        public SandboxRemoteProcess getLatestProcess(String sandboxInfoId) {
            SandboxRemoteProcess process = new SandboxRemoteProcess();
            process.sandboxProcessId = '0GR000000000001';
            process.sandboxInfoId = sandboxInfoId;
            process.status = processStatus;
            process.canonicalStatus = canonicalProcessStatus;
            return process;
        }

        public Map<String, SandboxRemoteProcess> getLatestProcessesBySandboxInfoId(Set<String> sandboxInfoIds) {
            Map<String, SandboxRemoteProcess> processesBySandboxInfoId = new Map<String, SandboxRemoteProcess>();
            for (String sandboxInfoId : sandboxInfoIds) {
                processesBySandboxInfoId.put(sandboxInfoId, getLatestProcess(sandboxInfoId));
            }
            return processesBySandboxInfoId;
        }

        public void activateSandboxProcess(String sandboxProcessId) {
            activateCalled = true;
            lastActivatedSandboxProcessId = sandboxProcessId;
        }

        public void deleteSandbox(String sandboxInfoId) {
            deleteCalled = true;
            lastDeletedSandboxInfoId = sandboxInfoId;
        }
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
