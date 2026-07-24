/**
 * @description
 * Central access point for the singleton pool control record.
 *
 * The scheduler needs a few runtime settings before it can run, but a freshly
 * installed package may not have a Sandbox_Manager_Control__c record yet. This
 * class therefore always returns safe defaults and creates the singleton lazily
 * when it writes scheduler health status after a run or after scheduling.
 */
public with sharing class SandboxManagerControl {
    /**
     * @description Name of the singleton record that stores global manager settings and health.
     */
    public static final String DEFAULT_RECORD_NAME = 'Default';
    /**
     * @description Default interval, in minutes, used when no control record or value exists yet.
     */
    public static final Integer DEFAULT_SCHEDULER_INTERVAL_MINUTES = 5;
    /**
     * @description Default initial delay, in seconds, for bootstrapping the first scheduler run.
     */
    public static final Integer DEFAULT_INITIAL_DELAY_SECONDS = 10;
    /**
     * @description Default number of consecutive failed runs that triggers an admin alert.
     */
    public static final Integer DEFAULT_FAILURE_ALERT_THRESHOLD = 3;

    /**
     * @description Immutable scheduler and capacity settings derived from the singleton control record.
     */
    public class Settings {
        /**
         * @description Number of minutes between normal reconciliation runs.
         */
        public Integer schedulerIntervalMinutes { get; private set; }

        /**
         * @description Number of seconds before the first run when the scheduler is restarted.
         */
        public Integer initialDelaySeconds { get; private set; }
        /**
         * @description Configured production Developer sandbox entitlement, or null when unrestricted locally.
         */
        private Integer developerSandboxCapacity;
        /**
         * @description Configured production Developer Pro sandbox entitlement, or null when unrestricted locally.
         */
        private Integer developerProSandboxCapacity;
        /**
         * @description Configured production Partial Copy sandbox entitlement, or null when unrestricted locally.
         */
        private Integer partialCopySandboxCapacity;
        /**
         * @description Configured production Full sandbox entitlement, or null when unrestricted locally.
         */
        private Integer fullSandboxCapacity;
        /**
         * @description Production My Domain name (e.g. "my-domain"), or null when not configured.
         * Used to build a direct sandbox login URL instead of falling back to test.salesforce.com.
         */
        public String productionMyDomain { get; private set; }

        /**
         * @description Creates an immutable settings snapshot from raw control-record values.
         */
        private Settings(
            Integer schedulerIntervalMinutes,
            Integer initialDelaySeconds,
            Integer developerSandboxCapacity,
            Integer developerProSandboxCapacity,
            Integer partialCopySandboxCapacity,
            Integer fullSandboxCapacity,
            String productionMyDomain
        ) {
            this.schedulerIntervalMinutes = schedulerIntervalMinutes;
            this.initialDelaySeconds = initialDelaySeconds;
            this.developerSandboxCapacity = developerSandboxCapacity;
            this.developerProSandboxCapacity = developerProSandboxCapacity;
            this.partialCopySandboxCapacity = partialCopySandboxCapacity;
            this.fullSandboxCapacity = fullSandboxCapacity;
            this.productionMyDomain = productionMyDomain;
        }

        /**
         * @description Returns the configured org-wide maximum for a normalized Salesforce sandbox license type.
         */
        public Integer maxActiveSandboxesFor(String licenseType) {
            String normalizedLicenseType = normalizeLicenseType(licenseType);
            if (normalizedLicenseType == 'DEVELOPER') {
                return developerSandboxCapacity;
            }
            if (normalizedLicenseType == 'DEVELOPER_PRO') {
                return developerProSandboxCapacity;
            }
            if (normalizedLicenseType == 'PARTIAL') {
                return partialCopySandboxCapacity;
            }
            if (normalizedLicenseType == 'FULL') {
                return fullSandboxCapacity;
            }
            return null;
        }
    }

    /**
     * @description Result object written after one scheduler execution.
     */
    public class RunResult {
        /**
         * @description Scheduler execution start timestamp.
         */
        public Datetime startedAt { get; private set; }

        /**
         * @description Scheduler execution finish timestamp.
         */
        public Datetime finishedAt { get; private set; }

        /**
         * @description Unhandled scheduler-level failure, if one occurred.
         */
        public Exception failure { get; private set; }

        /**
         * @description Creates a scheduler run result for control-record health logging.
         */
        public RunResult(Datetime startedAt, Datetime finishedAt, Exception failure) {
            this.startedAt = startedAt;
            this.finishedAt = finishedAt;
            this.failure = failure;
        }

        /**
         * @description Returns true when the scheduler run completed without an unhandled failure.
         */
        public Boolean isSuccess() {
            return failure == null;
        }
    }

    /**
     * @description Reads scheduler and capacity settings, returning safe defaults when the control record is missing.
     */
    public static Settings getSettings() {
        Sandbox_Manager_Control__c control = findControl();
        if (control == null) {
            return defaultSettings();
        }
        return new Settings(
            positiveIntegerOrDefault(control.SchedulerIntervalMinutes__c, DEFAULT_SCHEDULER_INTERVAL_MINUTES),
            positiveIntegerOrDefault(control.InitialDelaySeconds__c, DEFAULT_INITIAL_DELAY_SECONDS),
            positiveIntegerOrNull(control.DeveloperSandboxCapacity__c),
            positiveIntegerOrNull(control.DeveloperProSandboxCapacity__c),
            positiveIntegerOrNull(control.PartialCopySandboxCapacity__c),
            positiveIntegerOrNull(control.FullSandboxCapacity__c),
            normalizeMyDomain(control.ProductionMyDomain__c)
        );
    }

    /**
     * @description Records the next planned scheduler run without letting health logging break scheduling.
     */
    public static void recordScheduledRun(Datetime nextRunAt) {
        try {
            Sandbox_Manager_Control__c control = controlForUpdate();
            control.NextScheduledRunAt__c = nextRunAt;
            upsertWithBypass(control);
        } catch (Exception ex) {
            // Scheduler status must never prevent the scheduler from running.
        }
    }

    /**
     * @description Records the latest scheduler success or failure on the singleton control record.
     */
    public static void recordRunResult(RunResult result) {
        try {
            Sandbox_Manager_Control__c control = controlForUpdate();
            control.LastRunStartedAt__c = result.startedAt;
            control.LastRunFinishedAt__c = result.finishedAt;
            Boolean shouldSendFailureAlert = false;
            if (result.isSuccess()) {
                control.LastRunStatus__c = 'Success';
                control.LastSuccessfulRunAt__c = result.finishedAt;
                control.ConsecutiveFailureCount__c = 0;
                control.LastErrorMessage__c = null;
                control.FailureAlertSent__c = false;
            } else {
                control.LastRunStatus__c = 'Failed';
                control.LastErrorAt__c = result.finishedAt;
                control.LastErrorMessage__c = errorDetails(result.failure);
                Decimal previousFailures = control.ConsecutiveFailureCount__c == null ? 0 : control.ConsecutiveFailureCount__c;
                control.ConsecutiveFailureCount__c = previousFailures + 1;
                shouldSendFailureAlert = shouldAlert(control);
                if (shouldSendFailureAlert) {
                    control.FailureAlertSent__c = true;
                }
            }
            upsertWithBypass(control);
            if (shouldSendFailureAlert) {
                sendFailureAlert(control, result.failure);
            }
        } catch (Exception ex) {
            // Health logging is best effort. A failure here should not break the
            // self-rescheduling loop that keeps the pool recoverable.
        }
    }

    /**
     * @description
     * Decides whether the current failure should raise an admin alert. Alerts fire
     * once per failure streak: only when the consecutive failure count reaches the
     * configured threshold and no alert has been sent for the streak yet, and only
     * when at least one recipient is configured.
     */
    private static Boolean shouldAlert(Sandbox_Manager_Control__c control) {
        if (control.FailureAlertSent__c == true) {
            return false;
        }
        if (String.isBlank(control.AlertEmailRecipients__c)) {
            return false;
        }
        Integer threshold = positiveIntegerOrDefault(control.FailureAlertThreshold__c, DEFAULT_FAILURE_ALERT_THRESHOLD);
        Decimal failures = control.ConsecutiveFailureCount__c == null ? 0 : control.ConsecutiveFailureCount__c;
        return failures >= threshold;
    }

    /**
     * @description
     * Emails the configured recipients that reconciliation has failed repeatedly.
     * Email delivery is best effort and never propagates back into the scheduler.
     */
    private static void sendFailureAlert(Sandbox_Manager_Control__c control, Exception failure) {
        try {
            List<String> recipients = parseRecipients(control.AlertEmailRecipients__c);
            if (recipients.isEmpty()) {
                return;
            }
            Integer failures = (control.ConsecutiveFailureCount__c == null ? 0 : control.ConsecutiveFailureCount__c).intValue();
            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setToAddresses(recipients);
            email.setSubject('Sandbox Manager: reconciliation has failed ' + failures + ' times in a row');
            email.setPlainTextBody(
                'Sandbox Manager could not reconcile with production for ' + failures + ' consecutive runs.\n\n' +
                'Last error:\n' + (failure == null ? control.LastErrorMessage__c : failure.getMessage()) + '\n\n' +
                'Check the Named Credential to production and the Sandbox Manager Control record. ' +
                'You will not be alerted again until a run succeeds and the pool fails repeatedly once more.'
            );
            email.setSaveAsActivity(false);
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ email });
        } catch (Exception ex) {
            // Alerting is best effort: a deliverability or limit error must never break
            // the self-rescheduling reconciliation loop.
        }
    }

    /**
     * @description Splits the comma or semicolon separated recipient list into trimmed addresses.
     */
    private static List<String> parseRecipients(String rawRecipients) {
        List<String> recipients = new List<String>();
        if (String.isBlank(rawRecipients)) {
            return recipients;
        }
        for (String candidate : rawRecipients.split('[,;\\s]+')) {
            if (!String.isBlank(candidate)) {
                recipients.add(candidate.trim());
            }
        }
        return recipients;
    }

    /**
     * @description Returns default settings used before the singleton control record exists.
     */
    private static Settings defaultSettings() {
        return new Settings(
            DEFAULT_SCHEDULER_INTERVAL_MINUTES,
            DEFAULT_INITIAL_DELAY_SECONDS,
            null,
            null,
            null,
            null,
            null
        );
    }

    /**
     * @description
     * Normalizes an admin-entered My Domain value into just the domain prefix
     * (e.g. "my-domain"), tolerating a pasted full URL. Returns null when blank
     * so callers can fall back to a generic sandbox login page.
     */
    private static String normalizeMyDomain(String rawValue) {
        if (String.isBlank(rawValue)) {
            return null;
        }
        String value = rawValue.trim();
        value = value.removeStartIgnoreCase('https://');
        value = value.removeStartIgnoreCase('http://');
        value = value.removeEnd('/');
        value = value.removeEndIgnoreCase('.my.salesforce.com');
        return String.isBlank(value) ? null : value;
    }

    /**
     * @description Converts a decimal setting to a positive integer or returns the supplied default.
     */
    private static Integer positiveIntegerOrDefault(Decimal value, Integer defaultValue) {
        if (value == null || value <= 0) {
            return defaultValue;
        }
        return value.intValue();
    }

    /**
     * @description Returns the singleton control record for update, creating an in-memory default when missing.
     */
    private static Sandbox_Manager_Control__c controlForUpdate() {
        Sandbox_Manager_Control__c control = findControl();
        if (control != null) {
            return control;
        }
        return new Sandbox_Manager_Control__c(
            Name = DEFAULT_RECORD_NAME,
            SchedulerIntervalMinutes__c = DEFAULT_SCHEDULER_INTERVAL_MINUTES,
            InitialDelaySeconds__c = DEFAULT_INITIAL_DELAY_SECONDS,
            ConsecutiveFailureCount__c = 0
        );
    }

    /**
     * @description Finds the singleton control record without creating one.
     */
    private static Sandbox_Manager_Control__c findControl() {
        List<Sandbox_Manager_Control__c> controls = [
            SELECT Id, SchedulerIntervalMinutes__c, InitialDelaySeconds__c,
                DeveloperSandboxCapacity__c, DeveloperProSandboxCapacity__c,
                PartialCopySandboxCapacity__c, FullSandboxCapacity__c,
                ConsecutiveFailureCount__c, LastErrorMessage__c,
                AlertEmailRecipients__c, FailureAlertThreshold__c, FailureAlertSent__c,
                ProductionMyDomain__c
            FROM Sandbox_Manager_Control__c
            WHERE Name = :DEFAULT_RECORD_NAME
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC
            LIMIT 1
        ];
        return controls.isEmpty() ? null : controls[0];
    }

    /**
     * @description Converts a decimal capacity setting to a positive integer or null.
     */
    private static Integer positiveIntegerOrNull(Decimal value) {
        if (value == null || value <= 0) {
            return null;
        }
        return value.intValue();
    }

    /**
     * @description Normalizes Tooling API license type labels to the package's four capacity buckets.
     */
    private static String normalizeLicenseType(String licenseType) {
        return SandboxLicenseTypes.normalize(licenseType);
    }

    /**
     * @description Saves the control record while temporarily enabling trusted package DML.
     */
    private static void upsertWithBypass(Sandbox_Manager_Control__c control) {
        SandboxManagerDmlGuard.enableBypass();
        try {
            upsert as system control;
        } finally {
            SandboxManagerDmlGuard.disableBypass();
        }
    }

    /**
     * @description Formats an exception into a compact health-message string for the control record.
     */
    private static String errorDetails(Exception ex) {
        String details = ex.getTypeName() + ': ' + ex.getMessage();
        if (!String.isBlank(ex.getStackTraceString())) {
            details += '\n' + ex.getStackTraceString();
        }
        return details;
    }
}