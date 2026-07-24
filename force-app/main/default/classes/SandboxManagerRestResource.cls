/**
 * @description
 * REST facade consumed by the CLI plugin and other automation clients.
 *
 * The REST layer stays intentionally thin. It parses requests, delegates to
 * SandboxManagerService, and serializes user-facing responses. Business rules belong
 * in the service layer so LWC, CLI, and REST behavior stay consistent.
 */
@RestResource(urlMapping='/sandbox-manager/v1/*')
global with sharing class SandboxManagerRestResource {
    /**
     * @description Handles read-only CLI/API endpoints such as list, mine, and status.
     */
    @HttpGet
    global static void doGet() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            String action = currentAction();
            SandboxManagerService service = new SandboxManagerService();
            if (action == 'list') {
                response.responseBody = Blob.valueOf(JSON.serialize(service.listPool()));
                return;
            }
            if (action == 'mine') {
                response.responseBody = Blob.valueOf(JSON.serialize(service.mine()));
                return;
            }
            if (action == 'status') {
                Map<String, String> params = RestContext.request.params;
                response.responseBody = Blob.valueOf(JSON.serialize(service.status(params.get('sandbox'), params.get('template'))));
                return;
            }
            throw new SandboxManagerException('Unsupported GET action: ' + action + '.');
        } catch (Exception ex) {
            writeError(ex);
        }
    }

    /**
     * @description Handles mutating CLI/API endpoints such as claim, delete, reconcile, and scheduler start.
     */
    @HttpPost
    global static void doPost() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            String action = currentAction();
            String body = RestContext.request.requestBody == null ? '{}' : RestContext.request.requestBody.toString();
            SandboxManagerService service = new SandboxManagerService();

            if (action == 'claim') {
                SandboxManagerService.ClaimRequest request =
                    (SandboxManagerService.ClaimRequest) JSON.deserialize(body, SandboxManagerService.ClaimRequest.class);
                response.responseBody = Blob.valueOf(JSON.serialize(service.claim(request)));
                return;
            }
            if (action == 'delete') {
                Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(body);
                SandboxManagerService.SandboxResult result;
                // Prefer the new "purpose" key; fall back to the legacy "ticket"
                // key so callers that integrated directly against the REST API
                // before the Purpose relabeling keep working unchanged.
                String purposeValue = (String) payload.get('purpose');
                if (String.isBlank(purposeValue)) {
                    purposeValue = (String) payload.get('ticket');
                }
                if (!String.isBlank(purposeValue)) {
                    result = service.requestDeleteByTicket(purposeValue);
                } else {
                    result = service.requestDelete((String) payload.get('sandboxName'));
                }
                response.responseBody = Blob.valueOf(JSON.serialize(result));
                return;
            }
            if (action == 'reconcile') {
                SandboxManagerScheduler.requestRunSoon();
                response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
                    'status' => 'Scheduled'
                }));
                return;
            }
            if (action == 'start-scheduler') {
                SandboxManagerScheduler.ensureScheduled();
                response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
                    'status' => 'Scheduled'
                }));
                return;
            }
            throw new SandboxManagerException('Unsupported POST action: ' + action + '.');
        } catch (Exception ex) {
            writeError(ex);
        }
    }

    /**
     * @description Extracts the last REST path segment as the requested action name.
     */
    private static String currentAction() {
        String path = RestContext.request.requestURI;
        Integer pos = path.lastIndexOf('/');
        return pos < 0 ? '' : path.substring(pos + 1).toLowerCase();
    }

    /**
     * @description
     * Serializes a predictable error response with the exception type and message.
     *
     * Expected domain failures (validation, claim limits, capacity) are client
     * errors and return 400. Everything else is an unexpected server-side failure
     * and returns 500 so CLI and CI callers can distinguish "fix your request"
     * from "the manager itself broke".
     */
    private static void writeError(Exception ex) {
        RestContext.response.statusCode = ex instanceof SandboxManagerException ? 400 : 500;
        RestContext.response.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
            'error' => ex.getMessage(),
            'type' => ex.getTypeName()
        }));
    }
}
