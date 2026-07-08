@IsTest
private class SandboxInstanceTriggerHandlerTest {
    @IsTest
    static void activeSandboxNamesMustBeUniqueEvenWhenServiceBypassIsEnabled() {
        Sandbox_Template__c template = newTemplate('dev4x1');
        insert as system template;

        SandboxManagerDmlGuard.enableBypass();
        try {
            insert as system new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'dev4x1001',
                Index__c = 1,
                Status__c = 'Available'
            );

            Database.SaveResult duplicateResult = Database.insert(
                new Sandbox_Instance__c(
                    Template__c = template.Id,
                    SandboxName__c = 'dev4x1001',
                    Index__c = 2,
                    Status__c = 'Creating'
                ),
                false,
                AccessLevel.SYSTEM_MODE
            );

            System.assertEquals(false, duplicateResult.isSuccess());
            System.assert(
                duplicateResult.getErrors()[0].getMessage().contains('Sandbox Name is already used'),
                duplicateResult.getErrors()[0].getMessage()
            );
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
    }

    @IsTest
    static void finalHistoricalSandboxNamesRemainReusableHistory() {
        Sandbox_Template__c template = newTemplate('dev4x1');
        insert as system template;

        SandboxManagerDmlGuard.enableBypass();
        try {
            insert as system new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'dev4x1001',
                Index__c = 1,
                Status__c = 'Deleted',
                LastKnownRemoteStatus__c = 'Deleted',
                Ticket__c = 'OLD-123',
                ClaimDescription__c = 'Historical claim'
            );
            insert as system new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'dev4x1001',
                Index__c = 1,
                Status__c = 'FinalFailed',
                LastError__c = 'Historical create failure.'
            );

            insert as system new Sandbox_Instance__c(
                Template__c = template.Id,
                SandboxName__c = 'dev4x1001',
                Index__c = 1,
                Status__c = 'Creating'
            );
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }

        List<Sandbox_Instance__c> sandboxes = [
            SELECT SandboxName__c, Status__c, Ticket__c, ClaimDescription__c
            FROM Sandbox_Instance__c
            WHERE SandboxName__c = 'dev4x1001'
            WITH SYSTEM_MODE ORDER BY Status__c ASC
        ];
        System.assertEquals(3, sandboxes.size());
        System.assertEquals('Deleted', sandboxes[1].Status__c);
        System.assertEquals('OLD-123', sandboxes[1].Ticket__c);
        System.assertEquals('Historical claim', sandboxes[1].ClaimDescription__c);
        System.assertEquals('FinalFailed', sandboxes[2].Status__c);
    }

    private static Sandbox_Template__c newTemplate(String templateName) {
        return new Sandbox_Template__c(
            Name = templateName,
            SourceSandboxName__c = templateName,
            CloneNamePrefix__c = templateName,
            DesiredAvailableCount__c = 1,
            DefaultMaxClaimsPerUser__c = 1,
            ReleaseChannel__c = 'SalesforceDefault',
            ManagementMode__c = 'Pool',
            Active__c = true
        );
    }

    @IsTest
    static void adminCustomPermissionGatesManualMaintenance() {
        // The running test user does not hold the Sandbox Manager Admin custom permission.
        System.assertEquals(false, SandboxManagerDmlGuard.isAdmin());
        System.assertEquals(false, SandboxManagerDmlGuard.canManuallyMaintainPoolRecords());

        User adminUser = newUserWithAdminPermissionSet();
        System.runAs(adminUser) {
            System.assertEquals(true, SandboxManagerDmlGuard.isAdmin());
            System.assertEquals(true, SandboxManagerDmlGuard.canManuallyMaintainPoolRecords());
        }
    }

    private static User newUserWithAdminPermissionSet() {
        // The running user's profile is used because package-build test orgs do
        // not ship a 'Standard User' profile. The admin custom permission is
        // granted only through the permission set below, never by a profile.
        String unique = String.valueOf(Datetime.now().getTime());
        User adminUser = new User(
            Alias = 'smadm',
            Email = 'sandboxmanager.admin@example.com.invalid',
            LastName = 'SandboxManagerAdmin',
            Username = 'sandboxmanager.admin.' + unique + '@example.com.invalid',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'America/Los_Angeles',
            ProfileId = UserInfo.getProfileId()
        );
        insert as system adminUser;

        PermissionSet adminPermissionSet = [SELECT Id FROM PermissionSet WHERE Name = 'Sandbox_Manager_Admin' WITH SYSTEM_MODE LIMIT 1];
        insert as system new PermissionSetAssignment(
            AssigneeId = adminUser.Id,
            PermissionSetId = adminPermissionSet.Id
        );
        return adminUser;
    }
}