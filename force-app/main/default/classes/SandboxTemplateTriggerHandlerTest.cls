@IsTest
private class SandboxTemplateTriggerHandlerTest {
    @IsTest
    static void activeTemplatesCannotShareClonePrefix() {
        insert as system templateRecord('dev4x1', 'dev4x1', 'dev4x1', true);

        try {
            insert as system templateRecord('dev4x2', 'dev4x2', 'dev4x1', true);
            System.assert(false, 'Expected active clone prefix uniqueness validation.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('Clone Name Prefix'));
        }
    }

    @IsTest
    static void activeScheduledRefreshTemplatesCannotShareManagedSandboxName() {
        insert as system scheduledRefreshTemplate('qa-one', 'qa1', true);

        try {
            insert as system scheduledRefreshTemplate('qa-two', 'qa1', true);
            System.assert(false, 'Expected active managed sandbox name uniqueness validation.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('Managed Sandbox Name'));
        }
    }

    @IsTest
    static void activatingTemplateChecksExistingActiveTemplates() {
        insert as system templateRecord('dev4x1', 'dev4x1', 'dev4x1', true);
        Sandbox_Template__c inactiveDuplicate = templateRecord('dev4x2', 'dev4x2', 'dev4x1', false);
        insert as system inactiveDuplicate;

        inactiveDuplicate.Active__c = true;
        try {
            update as system inactiveDuplicate;
            System.assert(false, 'Expected activation conflict validation.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('Clone Name Prefix'));
        }
    }

    @IsTest
    static void inactiveTemplatesMayKeepHistoricalCollidingValues() {
        insert as system new List<Sandbox_Template__c>{
            templateRecord('dev4x1', 'dev4x1', 'dev4x1', false),
            templateRecord('dev4x2', 'dev4x1', 'dev4x1', false)
        };

        System.assertEquals(2, [
            SELECT COUNT()
            FROM Sandbox_Template__c
            WHERE CloneNamePrefix__c = 'dev4x1' WITH SYSTEM_MODE]);
    }

    @IsTest
    static void templatesCannotBeDeletedBecauseTheyOwnHistory() {
        Sandbox_Template__c template = templateRecord('dev4x1', 'dev4x1', 'dev4x1', false);
        insert as system template;

        try {
            delete as system template;
            System.assert(false, 'Expected template delete to be blocked.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('cannot be deleted'), ex.getMessage());
            System.assert(ex.getMessage().contains('Deactivate'), ex.getMessage());
        }
    }

    @IsTest
    static void changingRefreshIntervalRecalculatesNextRefreshFromLastCompletion() {
        Datetime lastCompleted = Datetime.newInstanceGmt(2026, 6, 3, 11, 55, 29);
        Sandbox_Template__c template = scheduledRefreshTemplate('qa-one', 'qa1', true);
        template.RefreshEveryDays__c = 5;
        insert as system template;

        SandboxManagerDmlGuard.enableBypass();
        try {
            update as system new Sandbox_Template__c(
                Id = template.Id,
                LastRefreshCompletedAt__c = lastCompleted,
                NextRefreshAt__c = lastCompleted.addDays(5).addHours(1)
            );
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }

        template = [
            SELECT RefreshEveryDays__c, LastRefreshCompletedAt__c, NextRefreshAt__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];
        template.RefreshEveryDays__c = 2;
        update as system template;

        Sandbox_Template__c updated = [
            SELECT RefreshEveryDays__c, LastRefreshCompletedAt__c, NextRefreshAt__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];
        System.assertEquals(2, updated.RefreshEveryDays__c);
        System.assertEquals(lastCompleted.addDays(2).addHours(1), updated.NextRefreshAt__c);
    }

    @IsTest
    static void manuallyChangingNextRefreshAtIsRejected() {
        Datetime manualNextRefresh = Datetime.newInstanceGmt(2026, 6, 4, 8, 0, 0);
        Sandbox_Template__c template = scheduledRefreshTemplate('qa-one', 'qa1', true);
        insert as system template;

        template = [
            SELECT NextRefreshAt__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];
        template.NextRefreshAt__c = manualNextRefresh;
        try {
            update as system template;
            System.assert(false, 'Expected manual Next Refresh At changes to be rejected.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('Next Refresh At'), ex.getMessage());
            System.assert(ex.getMessage().contains('calculated automatically'), ex.getMessage());
        }
    }

    @IsTest
    static void refreshIntervalMustRespectKnownSandboxLicenseType() {
        Sandbox_Template__c template = scheduledRefreshTemplate('qa-full', 'qa2', true);
        template.RefreshEveryDays__c = 30;
        insert as system template;

        SandboxManagerDmlGuard.enableBypass();
        try {
            update as system new Sandbox_Template__c(
                Id = template.Id,
                SandboxLicenseType__c = 'FULL'
            );
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }

        template = [
            SELECT RefreshEveryDays__c, SandboxLicenseType__c
            FROM Sandbox_Template__c
            WHERE Id = :template.Id WITH SYSTEM_MODE];
        template.RefreshEveryDays__c = 1;
        try {
            update as system template;
            System.assert(false, 'Expected invalid Full sandbox refresh interval to be rejected.');
        } catch (DmlException ex) {
            System.assert(ex.getMessage().contains('at least 29'), ex.getMessage());
            System.assert(ex.getMessage().contains('FULL'), ex.getMessage());
        }
    }

    private static Sandbox_Template__c templateRecord(String name, String sourceName, String prefix, Boolean active) {
        return new Sandbox_Template__c(
            Name = name,
            SourceSandboxName__c = sourceName,
            CloneNamePrefix__c = prefix,
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = active
        );
    }

    private static Sandbox_Template__c scheduledRefreshTemplate(String name, String managedSandboxName, Boolean active) {
        return new Sandbox_Template__c(
            Name = name,
            ManagementMode__c = 'ScheduledRefresh',
            SourceSandboxName__c = 'dev4x1',
            ManagedSandboxName__c = managedSandboxName,
            DesiredAvailableCount__c = 0,
            DefaultMaxClaimsPerUser__c = 1,
            RefreshEveryDays__c = 7,
            ReleaseChannel__c = 'SalesforceDefault',
            Active__c = active
        );
    }
}
