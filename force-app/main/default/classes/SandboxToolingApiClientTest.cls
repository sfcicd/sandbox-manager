@IsTest
private class SandboxToolingApiClientTest {
    @IsTest
    static void queryMethodsMapSandboxInfoRecords() {
        ToolingMock mock = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        SandboxToolingApiClient client = new SandboxToolingApiClient();

        SandboxRemoteInfo existing = client.findSandboxByName('dev4x1');
        SandboxRemoteInfo missing = client.findSandboxByName('missing');
        List<SandboxRemoteInfo> allSandboxes = client.listSandboxes();

        System.assertEquals('0GQ000000000001', existing.sandboxInfoId);
        System.assertEquals('dev4x1', existing.sandboxName);
        System.assertEquals('DEVELOPER', existing.licenseType);
        System.assertNotEquals(null, existing.lastSyncedAt);
        System.assertEquals(null, missing);
        System.assertEquals(2, allSandboxes.size());
        System.assertEquals('dev4x1', allSandboxes[0].sandboxName);
        System.assertEquals('qa1', allSandboxes[1].sandboxName);
    }

    @IsTest
    static void createCloneUsesDefaultApiShape() {
        ToolingMock mock = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        SandboxCloneRequest request = new SandboxCloneRequest();
        request.newSandboxName = 'dev4x1001';
        request.sourceSandboxName = 'dev4x1';
        request.description = 'Feature sandbox';
        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_DEFAULT;

        SandboxRemoteInfo created = new SandboxToolingApiClient().createClone(request);

        System.assertEquals('0GQ000000000099', created.sandboxInfoId);
        System.assertEquals('dev4x1001', created.sandboxName);
        System.assertEquals('0GQ000000000001', created.sourceId);
        System.assertEquals('CreateRequested', created.status);
        System.assertEquals(true, mock.createEndpoints[0].contains('/v67.0/tooling/sobjects/SandboxInfo'));
        System.assertEquals(false, mock.createPayloads[0].containsKey('IsNonPreview'));
        System.assertEquals('Feature sandbox', mock.createPayloads[0].get('Description'));
    }

    @IsTest
    static void createCloneSendsIsNonPreviewOnV66ForNonPreviewChannel() {
        ToolingMock mock = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        SandboxCloneRequest request = new SandboxCloneRequest();
        request.newSandboxName = 'qa1';
        request.sourceSandboxName = 'dev4x1';
        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_NON_PREVIEW;

        SandboxRemoteInfo created = new SandboxToolingApiClient().createClone(request);

        // IsNonPreview is sent directly on the current API version with a single request.
        System.assertEquals('qa1', created.sandboxName);
        System.assertEquals(1, mock.createEndpoints.size());
        System.assertEquals(true, mock.createEndpoints[0].contains('/v67.0/tooling/sobjects/SandboxInfo'));
        System.assertEquals(true, mock.createPayloads[0].containsKey('IsNonPreview'));
        System.assertEquals(true, mock.createPayloads[0].get('IsNonPreview'));
    }

    @IsTest
    static void createCloneReportsActionableErrorWhenPreviewFeatureDisabled() {
        ToolingMock mock = new ToolingMock();
        mock.failCreateWithPreviewFeatureError = true;
        Test.setMock(HttpCalloutMock.class, mock);

        SandboxCloneRequest request = new SandboxCloneRequest();
        request.newSandboxName = 'qa1';
        request.sourceSandboxName = 'dev4x1';
        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_PREVIEW;

        try {
            new SandboxToolingApiClient().createClone(request);
            System.assert(false, 'Expected a preview-feature error.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('preview sandbox feature'), ex.getMessage());
            System.assert(ex.getMessage().contains('Salesforce Default'), ex.getMessage());
        }
    }

    @IsTest
    static void createCloneUsesPreResolvedSourceIdWithoutLookup() {
        ToolingMock mock = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        SandboxCloneRequest request = new SandboxCloneRequest();
        request.newSandboxName = 'dev4x1002';
        request.sourceSandboxName = 'dev4x1';
        request.sourceSandboxInfoId = '0GQ000000000001';
        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_DEFAULT;

        SandboxRemoteInfo created = new SandboxToolingApiClient().createClone(request);

        // The source id was supplied, so no SandboxInfo-by-name query was issued and
        // the create still carries the correct SourceId.
        System.assertEquals(1, mock.createEndpoints.size());
        System.assertEquals(0, mock.sandboxByNameQueryCount);
        System.assertEquals('0GQ000000000001', mock.createPayloads[0].get('SourceId'));
        System.assertEquals('0GQ000000000001', created.sourceId);
    }

    @IsTest
    static void processQueriesResolveCanonicalStatusAndDates() {
        ToolingMock mock = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Map<String, SandboxRemoteProcess> latestBySandboxId =
            new SandboxToolingApiClient().getLatestProcessesBySandboxInfoId(new Set<String>{
                '0GQ000000000010',
                '0GQ000000000020',
                '0GQ000000000030',
                '0GQ000000000040'
            });

        SandboxRemoteProcess completed = latestBySandboxId.get('0GQ000000000010');
        SandboxRemoteProcess failed = latestBySandboxId.get('0GQ000000000020');
        SandboxRemoteProcess suspended = latestBySandboxId.get('0GQ000000000030');
        SandboxRemoteProcess activationPending = latestBySandboxId.get('0GQ000000000040');

        System.assertEquals(4, latestBySandboxId.size());
        System.assertEquals('0GR000000000010', completed.sandboxProcessId);
        System.assertEquals('Completed', completed.canonicalStatus);
        System.assertEquals('Completed', completed.status);
        System.assertEquals(Date.newInstance(2026, 1, 1), completed.startedAt.date());
        System.assertEquals(Date.newInstance(2026, 1, 1), completed.endedAt.date());
        System.assertEquals('Failed', failed.canonicalStatus);
        System.assertEquals('0GR000000000020', failed.sandboxProcessId);
        System.assertEquals('InProgress', suspended.canonicalStatus);
        System.assertEquals('Angehalten', suspended.status);
        System.assertEquals('ActivationPending', activationPending.canonicalStatus);
        System.assertEquals('Pending Activation', activationPending.status);

        SandboxRemoteProcess single = new SandboxToolingApiClient().getLatestProcess('0GQ000000000010');
        System.assertEquals('Completed', single.canonicalStatus);
    }

    @IsTest
    static void lifecycleMutationsUseExpectedMethodsAndBodies() {
        ToolingMock mock = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        SandboxToolingApiClient client = new SandboxToolingApiClient();
        client.refreshSandbox('0GQ000000000001', '0GQ000000000050', true);
        client.activateSandboxProcess('0GR000000000001');
        client.deleteSandbox('0GQ000000000001');

        System.assertEquals(3, mock.mutations.size());
        System.assertEquals('PATCH', mock.mutations[0].method);
        System.assertEquals(true, mock.mutations[0].endpoint.contains('/tooling/sobjects/SandboxInfo/0GQ000000000001'));
        Map<String, Object> refreshBody = (Map<String, Object>) JSON.deserializeUntyped(mock.mutations[0].body);
        System.assertEquals(true, refreshBody.get('AutoActivate'));
        // Salesforce requires SourceId (or LicenseType) on a refresh PATCH.
        System.assertEquals('0GQ000000000050', refreshBody.get('SourceId'));
        System.assertEquals('PATCH', mock.mutations[1].method);
        System.assertEquals('ACTIVATE', ((Map<String, Object>) JSON.deserializeUntyped(mock.mutations[1].body)).get('RefreshAction'));
        System.assertEquals('DELETE', mock.mutations[2].method);
    }

    @IsTest
    static void validationAndHttpErrorsAreUserFacing() {
        SandboxToolingApiClient client = new SandboxToolingApiClient();

        try {
            client.findSandboxByName(null);
            System.assert(false, 'Expected blank sandbox name to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('Sandbox name is required'), ex.getMessage());
        }

        try {
            client.deleteSandbox('');
            System.assert(false, 'Expected blank SandboxInfo id to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('SandboxInfo id is required'), ex.getMessage());
        }

        try {
            client.activateSandboxProcess('');
            System.assert(false, 'Expected blank SandboxProcess id to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('SandboxProcess id is required'), ex.getMessage());
        }

        ToolingMock mock = new ToolingMock();
        mock.failAllCalls = true;
        Test.setMock(HttpCalloutMock.class, mock);
        try {
            client.listSandboxes();
            System.assert(false, 'Expected HTTP error to fail.');
        } catch (SandboxManagerException ex) {
            System.assert(ex.getMessage().contains('Production Tooling API call failed: HTTP 500'), ex.getMessage());
            // The locale-independent errorCode must be part of the message so
            // downstream failure classification never parses localized text.
            System.assert(ex.getMessage().contains('(errorCodes: UNKNOWN_EXCEPTION)'), ex.getMessage());
        }
    }

    @IsTest
    static void cloneRequestReleaseChannelHelpersReturnExpectedValues() {
        SandboxCloneRequest request = new SandboxCloneRequest();
        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_DEFAULT;
        System.assertEquals(false, request.shouldSendIsNonPreview());
        System.assertEquals(null, request.isNonPreviewValue());

        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_PREVIEW;
        System.assertEquals(true, request.shouldSendIsNonPreview());
        System.assertEquals(false, request.isNonPreviewValue());

        request.releaseChannel = SandboxCloneRequest.RELEASE_CHANNEL_NON_PREVIEW;
        System.assertEquals(true, request.shouldSendIsNonPreview());
        System.assertEquals(true, request.isNonPreviewValue());
    }

    private class Mutation {
        public String method;
        public String endpoint;
        public String body;

        Mutation(HttpRequest request) {
            method = request.getMethod();
            endpoint = request.getEndpoint();
            body = request.getBody();
        }
    }

    private class ToolingMock implements HttpCalloutMock {
        public Boolean failAllCalls = false;
        public Boolean failCreateWithPreviewFeatureError = false;
        public Integer sandboxByNameQueryCount = 0;
        public List<String> createEndpoints = new List<String>();
        public List<Map<String, Object>> createPayloads = new List<Map<String, Object>>();
        public List<Mutation> mutations = new List<Mutation>();

        public HttpResponse respond(HttpRequest request) {
            if (failAllCalls) {
                return jsonResponse(500, '[{"message":"boom","errorCode":"UNKNOWN_EXCEPTION"}]');
            }

            String method = request.getMethod();
            String endpoint = request.getEndpoint();

            if (method == 'POST' && endpoint.contains('/tooling/sobjects/SandboxInfo')) {
                createEndpoints.add(endpoint);
                createPayloads.add((Map<String, Object>) JSON.deserializeUntyped(request.getBody()));
                if (failCreateWithPreviewFeatureError) {
                    return jsonResponse(400, '[{"errorCode":"FUNCTIONALITY_NOT_ENABLED","message":"Preview sandboxes are not enabled for this organization."}]');
                }
                return jsonResponse(201, '{"id":"0GQ000000000099","success":true,"errors":[]}');
            }

            if (method == 'PATCH' || method == 'DELETE') {
                mutations.add(new Mutation(request));
                return jsonResponse(method == 'DELETE' ? 204 : 204, '');
            }

            if (endpoint.contains('/tooling/query/nextSandboxInfoPage')) {
                return jsonResponse(200, queryResult(new List<Object>{
                    sandboxInfoRecord('0GQ000000000002', 'qa1', '0GQ000000000001', 'DEVELOPER_PRO')
                }));
            }

            String soql = queryFrom(endpoint);
            if (soql.contains('FROM SandboxInfo WHERE SandboxName =')) {
                sandboxByNameQueryCount++;
                return sandboxByName(soql);
            }
            if (soql == 'SELECT Id, SandboxName, SourceId, LicenseType FROM SandboxInfo') {
                return jsonResponse(200, queryResult(
                    new List<Object>{ sandboxInfoRecord('0GQ000000000001', 'dev4x1', null, 'DEVELOPER') },
                    false,
                    '/services/data/v66.0/tooling/query/nextSandboxInfoPage'
                ));
            }
            if (soql.contains('FROM SandboxProcess WHERE SandboxInfoId IN')) {
                return jsonResponse(200, queryResult(new List<Object>{
                    processRecord('0GR000000000010', '0GQ000000000010', 'sandbox10', 'Completed'),
                    processRecord('0GR000000000011', '0GQ000000000010', 'sandbox10', 'Older ignored'),
                    processRecord('0GR000000000020', '0GQ000000000020', 'sandbox20', 'Failed'),
                    processRecord('0GR000000000030', '0GQ000000000030', 'sandbox30', 'Angehalten'),
                    processRecord('0GR000000000040', '0GQ000000000040', 'sandbox40', 'Pending Activation')
                }));
            }
            if (soql.contains('FROM SandboxProcess WHERE Id IN')) {
                return jsonResponse(200, canonicalStatusResult(soql));
            }
            return jsonResponse(200, queryResult(new List<Object>()));
        }

        private HttpResponse sandboxByName(String soql) {
            if (soql.contains('missing')) {
                return jsonResponse(200, queryResult(new List<Object>()));
            }
            if (soql.contains('dev4x1')) {
                return jsonResponse(200, queryResult(new List<Object>{
                    sandboxInfoRecord('0GQ000000000001', 'dev4x1', null, 'DEVELOPER')
                }));
            }
            return jsonResponse(200, queryResult(new List<Object>()));
        }

        private String canonicalStatusResult(String soql) {
            List<Object> records = new List<Object>();
            if (soql.contains('Status IN (\'1\')')) {
                records.add(new Map<String, Object>{ 'Id' => '0GR000000000010' });
            } else if (soql.contains('Status IN (\'3\',\'G\')')) {
                records.add(new Map<String, Object>{ 'Id' => '0GR000000000020' });
            } else if (soql.contains('Status IN (\'4\')')) {
                records.add(new Map<String, Object>{ 'Id' => '0GR000000000040' });
            }
            return queryResult(records);
        }

        private Map<String, Object> sandboxInfoRecord(String idValue, String sandboxName, String sourceId, String licenseType) {
            return new Map<String, Object>{
                'Id' => idValue,
                'SandboxName' => sandboxName,
                'SourceId' => sourceId,
                'LicenseType' => licenseType
            };
        }

        private Map<String, Object> processRecord(String idValue, String sandboxInfoId, String sandboxName, String status) {
            return new Map<String, Object>{
                'Id' => idValue,
                'SandboxInfoId' => sandboxInfoId,
                'SandboxName' => sandboxName,
                'SandboxOrganization' => '00D000000000001',
                'Status' => status,
                'StartDate' => '2026-01-01T10:00:00.000+0000',
                'EndDate' => '2026-01-01T10:30:00.000+0000'
            };
        }

        private String queryFrom(String endpoint) {
            Integer pos = endpoint.indexOf('?q=');
            return pos < 0 ? '' : EncodingUtil.urlDecode(endpoint.substring(pos + 3), 'UTF-8');
        }

        private String queryResult(List<Object> records) {
            return queryResult(records, true, null);
        }

        private String queryResult(List<Object> records, Boolean done, String nextRecordsUrl) {
            Map<String, Object> result = new Map<String, Object>{
                'totalSize' => records.size(),
                'done' => done,
                'records' => records
            };
            if (!String.isBlank(nextRecordsUrl)) {
                result.put('nextRecordsUrl', nextRecordsUrl);
            }
            return JSON.serialize(result);
        }

        private HttpResponse jsonResponse(Integer statusCode, String body) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            response.setHeader('Content-Type', 'application/json');
            response.setBody(body);
            return response;
        }
    }
}