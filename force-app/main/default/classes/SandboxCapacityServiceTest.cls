@IsTest
private class SandboxCapacityServiceTest {
    @IsTest
    static void checkCreateCapacitySkipsUnconfiguredLicenseType() {
        SandboxCapacityService.CapacityCheckResult result =
            new SandboxCapacityService(new FakeProductionApi(0)).checkCreateCapacity('DEVELOPER');

        System.assertEquals(false, result.configured);
        System.assertEquals(true, result.hasCapacity);
        System.assert(result.message.contains('Capacity check skipped.'));
    }

    @IsTest
    static void checkCreateCapacityUsesControlCapacityFields() {
        insert as system new Sandbox_Manager_Control__c(
            Name = SandboxManagerControl.DEFAULT_RECORD_NAME,
            DeveloperSandboxCapacity__c = 1
        );

        SandboxCapacityService.CapacityCheckResult result =
            new SandboxCapacityService(new FakeProductionApi(1)).checkCreateCapacity('Developer Sandbox');

        System.assertEquals(true, result.configured);
        System.assertEquals(false, result.hasCapacity);
        System.assertEquals(1, result.maxActiveSandboxes);
        System.assertEquals(1, result.productionUsage);
        System.assertEquals(0, result.availableSlots);
    }

    private class FakeProductionApi implements SandboxProductionApi {
        private Integer developerSandboxCount;

        FakeProductionApi(Integer developerSandboxCount) {
            this.developerSandboxCount = developerSandboxCount;
        }

        public SandboxRemoteInfo findSandboxByName(String sandboxName) {
            SandboxRemoteInfo info = new SandboxRemoteInfo();
            info.sandboxInfoId = '0GQ000000000001';
            info.sandboxName = sandboxName;
            info.licenseType = 'DEVELOPER';
            return info;
        }

        public List<SandboxRemoteInfo> listSandboxes() {
            List<SandboxRemoteInfo> sandboxes = new List<SandboxRemoteInfo>();
            for (Integer i = 0; i < developerSandboxCount; i++) {
                SandboxRemoteInfo info = new SandboxRemoteInfo();
                info.sandboxInfoId = '0GQ00000000000' + i;
                info.sandboxName = 'dev' + i;
                info.licenseType = 'DEVELOPER';
                sandboxes.add(info);
            }
            return sandboxes;
        }

        public SandboxRemoteInfo createClone(SandboxCloneRequest request) {
            return null;
        }

        public void refreshSandbox(String sandboxInfoId, String sourceSandboxInfoId, Boolean autoActivate) {
        }

        public SandboxRemoteProcess getLatestProcess(String sandboxInfoId) {
            return null;
        }

        public Map<String, SandboxRemoteProcess> getLatestProcessesBySandboxInfoId(Set<String> sandboxInfoIds) {
            return new Map<String, SandboxRemoteProcess>();
        }

        public void activateSandboxProcess(String sandboxProcessId) {
        }

        public void deleteSandbox(String sandboxInfoId) {
        }
    }
}