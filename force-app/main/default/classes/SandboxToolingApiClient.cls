/**
 * @description
 * HTTP implementation of SandboxProductionApi using a Named Credential.
 *
 * The client calls the production org's Tooling API from the CICD sandbox. All
 * calls use one current Tooling API version. Preview and non-preview
 * clones send SandboxInfo.IsNonPreview directly; that release-channel control is a
 * Salesforce-gated feature, so when an org has not had preview sandboxes enabled
 * the create is reported with an actionable error instead of being assumed to work.
 */
public with sharing class SandboxToolingApiClient implements SandboxProductionApi {
    /**
     * @description Packaged Named Credential used for production Tooling API callouts.
     */
    private static final String NAMED_CREDENTIAL = 'Sandbox_Manager_Production';
    /**
     * @description
     * Tooling API version used for every production call. v67.0 is the floor across
     * all current Salesforce orgs; bump this single constant to adopt a newer version.
     */
    private static final String DEFAULT_API_VERSION = 'v67.0';

    /**
     * @description Finds one production SandboxInfo record by sandbox name.
     */
    public SandboxRemoteInfo findSandboxByName(String sandboxName) {
        if (String.isBlank(sandboxName)) {
            throw new SandboxManagerException('Sandbox name is required.');
        }
        String soql = 'SELECT Id, SandboxName, SourceId, LicenseType FROM SandboxInfo WHERE SandboxName = \'' +
            String.escapeSingleQuotes(sandboxName) + '\' LIMIT 1';
        List<Object> records = queryTooling(DEFAULT_API_VERSION, soql);
        if (records == null || records.isEmpty()) {
            return null;
        }
        return toRemoteInfo((Map<String, Object>) records[0]);
    }

    /**
     * @description Lists all production SandboxInfo records visible to the integration user.
     */
    public List<SandboxRemoteInfo> listSandboxes() {
        String soql = 'SELECT Id, SandboxName, SourceId, LicenseType FROM SandboxInfo';
        List<SandboxRemoteInfo> sandboxes = new List<SandboxRemoteInfo>();
        List<Object> records = queryTooling(DEFAULT_API_VERSION, soql);
        if (records == null) {
            return sandboxes;
        }
        for (Object record : records) {
            sandboxes.add(toRemoteInfo((Map<String, Object>) record));
        }
        return sandboxes;
    }

    /**
     * @description Creates a clone through production SandboxInfo on the configured Tooling API version.
     */
    public SandboxRemoteInfo createClone(SandboxCloneRequest request) {
        validateCreateRequest(request);

        String sourceId = resolveSourceSandboxInfoId(request);
        Map<String, Object> payload = buildCreatePayload(request, sourceId);
        try {
            return createSandbox(DEFAULT_API_VERSION, payload, request.newSandboxName);
        } catch (SandboxManagerException ex) {
            if (request.shouldSendIsNonPreview() && isReleaseChannelUnavailable(ex)) {
                throw new SandboxManagerException(
                    'Salesforce rejected the requested release channel (' + request.releaseChannel +
                    ') for sandbox ' + request.newSandboxName +
                    '. Creating Preview or Non-Preview sandboxes requires the preview sandbox feature, which ' +
                    'Salesforce must enable for this production org. Set the template Release Channel to ' +
                    '"Salesforce Default", or ask Salesforce support to enable preview sandboxes. ' +
                    'Original error: ' + ex.getMessage()
                );
            }
            throw ex;
        }
    }

    /**
     * @description
     * Detects a create failure caused by the release-channel (IsNonPreview) feature
     * not being available in the production org. Duplicate-name and capacity errors
     * are deliberately excluded so they keep their own handling and messages.
     *
     * Salesforce reports this rejection without a dedicated errorCode, so this check
     * has to inspect the (localized) message text. It only affects how friendly the
     * error message is — a miss still surfaces the raw Salesforce error. Running the
     * integration user in English keeps this detection reliable (see setup guide).
     */
    private static Boolean isReleaseChannelUnavailable(Exception ex) {
        String message = ex == null ? null : ex.getMessage();
        if (String.isBlank(message)) {
            return false;
        }
        String upper = message.toUpperCase();
        if (upper.contains('DUPLICATE_VALUE')) {
            return false;
        }
        return upper.contains('PREVIEW');
    }

    /**
     * @description
     * Returns the source SandboxInfo id, preferring a pre-resolved id supplied by the
     * caller and otherwise looking the source sandbox up by name.
     */
    private String resolveSourceSandboxInfoId(SandboxCloneRequest request) {
        if (!String.isBlank(request.sourceSandboxInfoId)) {
            return request.sourceSandboxInfoId;
        }
        SandboxRemoteInfo source = findSandboxByName(request.sourceSandboxName);
        if (source == null) {
            throw new SandboxManagerException('Source sandbox not found in production: ' + request.sourceSandboxName + '.');
        }
        return source.sandboxInfoId;
    }

    /**
     * @description
     * Requests a production sandbox refresh.
     *
     * Salesforce rejects a SandboxInfo refresh PATCH that does not specify the clone
     * source or a license type ("Specify a LicenseType value or a SourceId value."),
     * so the source SandboxInfo id is always included in the refresh payload.
     */
    public void refreshSandbox(String sandboxInfoId, String sourceSandboxInfoId, Boolean autoActivate) {
        if (String.isBlank(sandboxInfoId)) {
            throw new SandboxManagerException('SandboxInfo id is required.');
        }
        if (String.isBlank(sourceSandboxInfoId)) {
            throw new SandboxManagerException('Source SandboxInfo id is required to refresh a sandbox.');
        }
        Map<String, Object> payload = new Map<String, Object>{
            'SourceId' => sourceSandboxInfoId,
            'AutoActivate' => autoActivate == true
        };
        send(DEFAULT_API_VERSION, 'PATCH', '/tooling/sobjects/SandboxInfo/' + EncodingUtil.urlEncode(sandboxInfoId, 'UTF-8'), JSON.serialize(payload));
    }

    /**
     * @description Returns the latest production process for one SandboxInfo id.
     */
    public SandboxRemoteProcess getLatestProcess(String sandboxInfoId) {
        if (String.isBlank(sandboxInfoId)) {
            throw new SandboxManagerException('SandboxInfo id is required.');
        }
        return getLatestProcessesBySandboxInfoId(new Set<String>{ sandboxInfoId }).get(sandboxInfoId);
    }

    /**
     * @description Returns the latest production process for each SandboxInfo id in bulk.
     */
    public Map<String, SandboxRemoteProcess> getLatestProcessesBySandboxInfoId(Set<String> sandboxInfoIds) {
        Map<String, SandboxRemoteProcess> latestBySandboxInfoId = new Map<String, SandboxRemoteProcess>();
        if (sandboxInfoIds == null || sandboxInfoIds.isEmpty()) {
            return latestBySandboxInfoId;
        }

        Set<String> latestProcessIds = new Set<String>();
        for (List<String> sandboxInfoIdChunk : chunks(new List<String>(sandboxInfoIds), 200)) {
            String soql = 'SELECT Id, SandboxInfoId, SandboxName, SandboxOrganization, Status, StartDate, EndDate ' +
                'FROM SandboxProcess WHERE SandboxInfoId IN (' + quotedValues(sandboxInfoIdChunk) +
                ') ORDER BY CreatedDate DESC';
            List<Object> records = queryTooling(DEFAULT_API_VERSION, soql);
            if (records == null) {
                continue;
            }

            for (Object record : records) {
                SandboxRemoteProcess process = toRemoteProcess((Map<String, Object>) record);
                if (String.isBlank(process.sandboxInfoId) || latestBySandboxInfoId.containsKey(process.sandboxInfoId)) {
                    continue;
                }
                latestBySandboxInfoId.put(process.sandboxInfoId, process);
                latestProcessIds.add(process.sandboxProcessId);
            }
        }

        Map<String, String> canonicalStatusByProcessId = resolveCanonicalProcessStatuses(latestProcessIds);
        for (SandboxRemoteProcess process : latestBySandboxInfoId.values()) {
            process.canonicalStatus = canonicalStatusByProcessId.containsKey(process.sandboxProcessId)
                ? canonicalStatusByProcessId.get(process.sandboxProcessId)
                : 'InProgress';
        }
        return latestBySandboxInfoId;
    }

    /**
     * @description Requests deletion of a production SandboxInfo record.
     */
    public void deleteSandbox(String sandboxInfoId) {
        if (String.isBlank(sandboxInfoId)) {
            throw new SandboxManagerException('SandboxInfo id is required.');
        }
        send(DEFAULT_API_VERSION, 'DELETE', '/tooling/sobjects/SandboxInfo/' + EncodingUtil.urlEncode(sandboxInfoId, 'UTF-8'), null);
    }

    /**
     * @description Requests activation of a production SandboxProcess in Pending Activation.
     */
    public void activateSandboxProcess(String sandboxProcessId) {
        if (String.isBlank(sandboxProcessId)) {
            throw new SandboxManagerException('SandboxProcess id is required.');
        }
        Map<String, Object> payload = new Map<String, Object>{
            'RefreshAction' => 'ACTIVATE'
        };
        send(DEFAULT_API_VERSION, 'PATCH', '/tooling/sobjects/SandboxProcess/' + EncodingUtil.urlEncode(sandboxProcessId, 'UTF-8'), JSON.serialize(payload));
    }

    /**
     * @description
     * Builds an HTTP request against the Named Credential for the requested API version.
     */
    private HttpRequest newRequest(String apiVersion, String method, String path) {
        HttpRequest request = new HttpRequest();
        request.setMethod(method);
        request.setEndpoint('callout:' + NAMED_CREDENTIAL + '/services/data/' + apiVersion + path);
        request.setHeader('Content-Type', 'application/json');
        return request;
    }

    /**
     * @description
     * Creates a SandboxInfo record and maps the Tooling API creation response.
     */
    private SandboxRemoteInfo createSandbox(String apiVersion, Map<String, Object> payload, String sandboxName) {
        Map<String, Object> result = sendJson(apiVersion, 'POST', '/tooling/sobjects/SandboxInfo', JSON.serialize(payload));
        SandboxRemoteInfo info = new SandboxRemoteInfo();
        info.sandboxInfoId = (String) result.get('id');
        info.sandboxName = sandboxName;
        info.sourceId = (String) payload.get('SourceId');
        info.status = 'CreateRequested';
        info.lastSyncedAt = System.now();
        return info;
    }

    /**
     * @description
     * Validates only fields required before we start production callouts.
     */
    private static void validateCreateRequest(SandboxCloneRequest request) {
        if (request == null) {
            throw new SandboxManagerException('Clone request is required.');
        }
        if (String.isBlank(request.newSandboxName)) {
            throw new SandboxManagerException('New sandbox name is required.');
        }
        if (String.isBlank(request.sourceSandboxName)) {
            throw new SandboxManagerException('Source sandbox name is required.');
        }
        if (request.newSandboxName.length() > 10) {
            throw new SandboxManagerException('New sandbox name must be 10 characters or less.');
        }
    }

    /**
     * @description
     * Builds the Tooling API SandboxInfo payload.
     *
     * LicenseType is intentionally omitted when cloning via SourceId, because
     * Salesforce documentation requires it to be null for clone-from-source flows.
     */
    private static Map<String, Object> buildCreatePayload(SandboxCloneRequest request, String sourceId) {
        Map<String, Object> payload = new Map<String, Object>{
            'SandboxName' => request.newSandboxName,
            'SourceId' => sourceId
        };
        if (!String.isBlank(request.description)) {
            payload.put('Description', request.description);
        }
        if (request.shouldSendIsNonPreview()) {
            payload.put('IsNonPreview', request.isNonPreviewValue());
        }
        return payload;
    }

    /**
     * @description Sends one JSON Tooling API request and deserializes the object response.
     */
    private Map<String, Object> sendJson(String apiVersion, String method, String path, String body) {
        HttpResponse response = send(apiVersion, method, path, body);
        if (String.isBlank(response.getBody())) {
            return new Map<String, Object>();
        }
        return (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
    }

    /**
     * @description
     * Reads all Tooling API query pages. The Tooling API returns a nextRecordsUrl
     * when a result exceeds one response page, and reconciliation depends on
     * seeing the complete production sandbox inventory.
     */
    private List<Object> queryTooling(String apiVersion, String soql) {
        List<Object> allRecords = new List<Object>();
        String path = '/tooling/query/?q=' + EncodingUtil.urlEncode(soql, 'UTF-8');
        while (!String.isBlank(path)) {
            Map<String, Object> result = sendJson(apiVersion, 'GET', path, null);
            List<Object> records = (List<Object>) result.get('records');
            if (records != null) {
                allRecords.addAll(records);
            }
            path = toolingPathFromNextRecordsUrl((String) result.get('nextRecordsUrl'));
        }
        return allRecords;
    }

    /**
     * @description Converts Salesforce's absolute or relative nextRecordsUrl into a callout path.
     */
    private static String toolingPathFromNextRecordsUrl(String nextRecordsUrl) {
        if (String.isBlank(nextRecordsUrl)) {
            return null;
        }
        Integer toolingPathStart = nextRecordsUrl.indexOf('/tooling/');
        if (toolingPathStart < 0) {
            throw new SandboxManagerException('Unexpected Tooling API nextRecordsUrl: ' + nextRecordsUrl);
        }
        return nextRecordsUrl.substring(toolingPathStart);
    }

    /**
     * @description Sends one raw HTTP request and converts non-success responses into domain errors.
     */
    private HttpResponse send(String apiVersion, String method, String path, String body) {
        HttpRequest request = newRequest(apiVersion, method, path);
        if (body != null) {
            request.setBody(body);
        }

        HttpResponse response = new Http().send(request);
        Integer statusCode = response.getStatusCode();
        if (statusCode < 200 || statusCode >= 300) {
            throw new SandboxManagerException(
                'Production Tooling API call failed: HTTP ' + statusCode +
                errorCodeSummary(response.getBody()) + ' ' + response.getBody()
            );
        }
        return response;
    }

    /**
     * @description
     * Extracts Salesforce errorCode values from an error response body into a
     * stable, locale-independent marker such as " (errorCodes: DUPLICATE_VALUE)".
     *
     * Salesforce localizes error *messages* into the integration user's language,
     * so downstream failure classification (for example duplicate-name detection
     * in the reconciler) must never depend on message text. The errorCode values
     * are constants and safe to match on.
     */
    private static String errorCodeSummary(String responseBody) {
        List<String> errorCodes = new List<String>();
        try {
            Object parsed = JSON.deserializeUntyped(responseBody);
            if (parsed instanceof List<Object>) {
                for (Object entry : (List<Object>) parsed) {
                    if (entry instanceof Map<String, Object>) {
                        String errorCode = (String) ((Map<String, Object>) entry).get('errorCode');
                        if (!String.isBlank(errorCode)) {
                            errorCodes.add(errorCode);
                        }
                    }
                }
            }
        } catch (Exception ex) {
            // Non-JSON error bodies (proxies, HTML error pages) carry no errorCode.
        }
        return errorCodes.isEmpty() ? '' : ' (errorCodes: ' + String.join(errorCodes, ', ') + ')';
    }

    /**
     * @description Maps a Tooling API SandboxInfo JSON record into the internal DTO.
     */
    private static SandboxRemoteInfo toRemoteInfo(Map<String, Object> record) {
        SandboxRemoteInfo info = new SandboxRemoteInfo();
        info.sandboxInfoId = (String) record.get('Id');
        info.sandboxName = (String) record.get('SandboxName');
        info.sourceId = (String) record.get('SourceId');
        info.licenseType = (String) record.get('LicenseType');
        info.lastSyncedAt = System.now();
        return info;
    }

    /**
     * @description Maps a Tooling API SandboxProcess JSON record into the internal DTO.
     */
    private static SandboxRemoteProcess toRemoteProcess(Map<String, Object> record) {
        SandboxRemoteProcess process = new SandboxRemoteProcess();
        process.sandboxProcessId = (String) record.get('Id');
        process.sandboxInfoId = (String) record.get('SandboxInfoId');
        process.sandboxName = (String) record.get('SandboxName');
        process.organizationId = (String) record.get('SandboxOrganization');
        process.status = (String) record.get('Status');
        process.startedAt = parseDatetime((String) record.get('StartDate'));
        process.endedAt = parseDatetime((String) record.get('EndDate'));
        return process;
    }

    /**
     * @description
     * Resolves SandboxProcess state through database status values instead of the
     * localized Status label returned by normal queries. Salesforce has a known
     * Tooling API behavior where filtering requires database values such as
     * Status = '1' even though selecting Status returns a translated label.
     */
    private Map<String, String> resolveCanonicalProcessStatuses(Set<String> sandboxProcessIds) {
        Map<String, String> canonicalStatusByProcessId = new Map<String, String>();
        if (sandboxProcessIds == null || sandboxProcessIds.isEmpty()) {
            return canonicalStatusByProcessId;
        }

        for (List<String> sandboxProcessIdChunk : chunks(new List<String>(sandboxProcessIds), 200)) {
            putMatchingProcessStatuses(canonicalStatusByProcessId, sandboxProcessIdChunk, new List<String>{ '1' }, 'Completed');
            putMatchingProcessStatuses(canonicalStatusByProcessId, sandboxProcessIdChunk, new List<String>{ '3', 'G' }, 'Failed');
            putMatchingProcessStatuses(canonicalStatusByProcessId, sandboxProcessIdChunk, new List<String>{ '4' }, 'ActivationPending');
            putMatchingProcessStatuses(canonicalStatusByProcessId, sandboxProcessIdChunk, new List<String>{ 'D' }, 'Deleted');
            putMatchingProcessStatuses(canonicalStatusByProcessId, sandboxProcessIdChunk, new List<String>{ 'E', 'L' }, 'Deleting');
        }
        return canonicalStatusByProcessId;
    }

    /**
     * @description Adds process ids that match one canonical status query to the resolver result.
     */
    private void putMatchingProcessStatuses(
        Map<String, String> canonicalStatusByProcessId,
        List<String> sandboxProcessIds,
        List<String> databaseStatusValues,
        String canonicalStatus
    ) {
        String soql = 'SELECT Id FROM SandboxProcess WHERE Id IN (' + quotedValues(sandboxProcessIds) +
            ') AND Status IN (' + quotedValues(databaseStatusValues) + ')';
        List<Object> records = queryTooling(DEFAULT_API_VERSION, soql);
        if (records == null) {
            return;
        }
        for (Object record : records) {
            String processId = (String) ((Map<String, Object>) record).get('Id');
            canonicalStatusByProcessId.put(processId, canonicalStatus);
        }
    }

    /**
     * @description Splits a list into deterministic chunks for safe SOQL IN clauses.
     */
    private static List<List<String>> chunks(List<String> values, Integer chunkSize) {
        List<List<String>> chunkedValues = new List<List<String>>();
        if (values == null || values.isEmpty()) {
            return chunkedValues;
        }
        Integer safeChunkSize = chunkSize == null || chunkSize <= 0 ? 200 : chunkSize;
        for (Integer startIndex = 0; startIndex < values.size(); startIndex += safeChunkSize) {
            List<String> chunk = new List<String>();
            Integer endIndex = Math.min(startIndex + safeChunkSize, values.size());
            for (Integer valueIndex = startIndex; valueIndex < endIndex; valueIndex++) {
                chunk.add(values[valueIndex]);
            }
            chunkedValues.add(chunk);
        }
        return chunkedValues;
    }

    /**
     * @description Formats string values for a Tooling API SOQL IN clause.
     */
    private static String quotedValues(List<String> values) {
        List<String> quoted = new List<String>();
        for (String value : values) {
            quoted.add('\'' + String.escapeSingleQuotes(value) + '\'');
        }
        return String.join(quoted, ',');
    }

    /**
     * @description Parses Salesforce REST datetime strings into Apex Datetime values.
     */
    private static Datetime parseDatetime(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        return (Datetime) JSON.deserialize('"' + value + '"', Datetime.class);
    }
}