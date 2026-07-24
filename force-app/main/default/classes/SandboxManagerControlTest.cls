@IsTest
private class SandboxManagerControlTest {
    @IsTest
    static void settingsUseDefaultsWhenControlRecordIsMissing() {
        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();

        System.assertEquals(5, settings.schedulerIntervalMinutes);
        System.assertEquals(10, settings.initialDelaySeconds);
        System.assertEquals(null, settings.maxActiveSandboxesFor('DEVELOPER'));
    }

    @IsTest
    static void settingsUseConfiguredPositiveValues() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            SchedulerIntervalMinutes__c = 12,
            InitialDelaySeconds__c = 30,
            DeveloperSandboxCapacity__c = 25,
            DeveloperProSandboxCapacity__c = 15,
            PartialCopySandboxCapacity__c = 5,
            FullSandboxCapacity__c = 1
        );

        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();

        System.assertEquals(12, settings.schedulerIntervalMinutes);
        System.assertEquals(30, settings.initialDelaySeconds);
        System.assertEquals(25, settings.maxActiveSandboxesFor('Developer'));
        System.assertEquals(15, settings.maxActiveSandboxesFor('DEVELOPER_PRO'));
        System.assertEquals(5, settings.maxActiveSandboxesFor('Partial Copy'));
        System.assertEquals(1, settings.maxActiveSandboxesFor('FULL'));
    }

    @IsTest
    static void settingsNormalizeProductionMyDomain() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            ProductionMyDomain__c = ' https://my-domain.my.salesforce.com/ '
        );

        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();

        System.assertEquals('my-domain', settings.productionMyDomain);
    }

    @IsTest
    static void settingsProductionMyDomainIsNullWhenNotConfigured() {
        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();

        System.assertEquals(null, settings.productionMyDomain);
    }

    @IsTest
    static void recordScheduledRunCreatesMissingControlRecord() {
        Datetime nextRunAt = System.now().addMinutes(5);

        SandboxManagerControl.recordScheduledRun(nextRunAt);

        Sandbox_Manager_Control__c control = singleControlRecord();
        System.assertEquals(SandboxManagerControl.DEFAULT_RECORD_NAME, control.Name);
        System.assertEquals(5, control.SchedulerIntervalMinutes__c);
        System.assertEquals(10, control.InitialDelaySeconds__c);
        System.assertEquals(nextRunAt, control.NextScheduledRunAt__c);
    }

    @IsTest
    static void recordRunResultUpdatesSuccessAndFailureHealth() {
        Datetime startedAt = System.now().addMinutes(-1);
        Datetime failedAt = System.now();

        SandboxManagerControl.recordRunResult(
            new SandboxManagerControl.RunResult(startedAt, failedAt, new SandboxManagerException('Production is unavailable.'))
        );

        Sandbox_Manager_Control__c failedControl = singleControlRecord();
        System.assertEquals('Failed', failedControl.LastRunStatus__c);
        System.assertEquals(1, failedControl.ConsecutiveFailureCount__c);
        System.assertEquals(failedAt, failedControl.LastErrorAt__c);
        System.assert(failedControl.LastErrorMessage__c.contains('Production is unavailable.'));

        Datetime successAt = System.now().addMinutes(1);
        SandboxManagerControl.recordRunResult(new SandboxManagerControl.RunResult(startedAt, successAt, null));

        Sandbox_Manager_Control__c successControl = singleControlRecord();
        System.assertEquals('Success', successControl.LastRunStatus__c);
        System.assertEquals(0, successControl.ConsecutiveFailureCount__c);
        System.assertEquals(successAt, successControl.LastSuccessfulRunAt__c);
        System.assertEquals(null, successControl.LastErrorMessage__c);
    }

    @IsTest
    static void manualMaintenanceCanOnlyChangeSchedulerSettings() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            SchedulerIntervalMinutes__c = 5,
            InitialDelaySeconds__c = 10
        );

        Sandbox_Manager_Control__c control = singleControlRecord();
        control.SchedulerIntervalMinutes__c = 15;
        control.InitialDelaySeconds__c = 20;
        control.DeveloperSandboxCapacity__c = 40;
        update as system control;

        Sandbox_Manager_Control__c updatedControl = singleControlRecord();
        System.assertEquals(15, updatedControl.SchedulerIntervalMinutes__c);
        System.assertEquals(20, updatedControl.InitialDelaySeconds__c);
        System.assertEquals(40, updatedControl.DeveloperSandboxCapacity__c);

        updatedControl.LastRunStatus__c = 'Success';
        try {
            update as system updatedControl;
            System.assert(false, 'Manual status updates should be rejected.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('Scheduler status fields are maintained by Sandbox Manager'));
        }
    }

    @IsTest
    static void manualMaintenanceCannotDeleteControlRecord() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            SchedulerIntervalMinutes__c = 5,
            InitialDelaySeconds__c = 10
        );

        try {
            delete as system singleControlRecord();
            System.assert(false, 'Manual deletes should be rejected.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('cannot be deleted manually'));
        }
    }

    @IsTest
    static void recordRunResultAlertsOncePerFailureStreak() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            AlertEmailRecipients__c = 'ops@example.com.invalid',
            FailureAlertThreshold__c = 2
        );
        Datetime startedAt = System.now().addMinutes(-1);

        // First failure: below threshold, no alert yet.
        SandboxManagerControl.recordRunResult(
            new SandboxManagerControl.RunResult(startedAt, System.now(), new SandboxManagerException('Prod down.'))
        );
        System.assertEquals(false, singleControlRecord().FailureAlertSent__c);

        // Second failure reaches the threshold and raises the alert exactly once.
        SandboxManagerControl.recordRunResult(
            new SandboxManagerControl.RunResult(startedAt, System.now(), new SandboxManagerException('Prod down.'))
        );
        Sandbox_Manager_Control__c alerted = singleControlRecord();
        System.assertEquals(2, alerted.ConsecutiveFailureCount__c);
        System.assertEquals(true, alerted.FailureAlertSent__c);

        // Third failure stays alerted but does not flip the flag back.
        SandboxManagerControl.recordRunResult(
            new SandboxManagerControl.RunResult(startedAt, System.now(), new SandboxManagerException('Prod down.'))
        );
        System.assertEquals(true, singleControlRecord().FailureAlertSent__c);

        // Recovery clears the streak so the next streak can alert again.
        SandboxManagerControl.recordRunResult(new SandboxManagerControl.RunResult(startedAt, System.now(), null));
        Sandbox_Manager_Control__c recovered = singleControlRecord();
        System.assertEquals(0, recovered.ConsecutiveFailureCount__c);
        System.assertEquals(false, recovered.FailureAlertSent__c);
    }

    @IsTest
    static void recordRunResultDoesNotAlertWithoutRecipients() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            FailureAlertThreshold__c = 1
        );

        SandboxManagerControl.recordRunResult(
            new SandboxManagerControl.RunResult(System.now(), System.now(), new SandboxManagerException('Prod down.'))
        );

        Sandbox_Manager_Control__c control = singleControlRecord();
        System.assertEquals(1, control.ConsecutiveFailureCount__c);
        System.assertEquals(false, control.FailureAlertSent__c);
    }

    private static Sandbox_Manager_Control__c singleControlRecord() {
        return [
            SELECT Name, SchedulerIntervalMinutes__c, InitialDelaySeconds__c,
                DeveloperSandboxCapacity__c, DeveloperProSandboxCapacity__c,
                PartialCopySandboxCapacity__c, FullSandboxCapacity__c,
                NextScheduledRunAt__c, LastRunStatus__c, LastErrorAt__c,
                LastErrorMessage__c, LastSuccessfulRunAt__c, ConsecutiveFailureCount__c,
                AlertEmailRecipients__c, FailureAlertThreshold__c, FailureAlertSent__c
            FROM Sandbox_Manager_Control__c
            WITH SYSTEM_MODE LIMIT 1
        ];
    }
}