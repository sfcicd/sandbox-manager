/**
 * @description
 * Self-healing scheduler for regular reconciliation.
 *
 * Salesforce does not support a true "every five minutes" recurring Scheduled
 * Apex expression through System.schedule(), so this class uses the standard
 * self-rescheduling pattern. The scheduled execution itself only delegates to a
 * future method because production Tooling API callouts must run outside the
 * Scheduled Apex execution context. The future method performs reconciliation
 * and then schedules the next one-time execution. Read-only API calls use
 * ensureScheduled() as a safety net. Mutating API calls and template changes use
 * requestRunSoon(), which advances the same one-time loop when production work
 * should start immediately.
 */
global with sharing class SandboxManagerScheduler implements Schedulable {
    /**
     * @description Prefix used by obsolete scheduler job names that earlier builds created.
     */
    private static final String LEGACY_RECONCILIATION_PREFIX = 'Sandbox Manager Reconciliation';
    /**
     * @description Stable single job name used by the self-rescheduling loop.
     */
    private static final String JOB_NAME = 'Sandbox Manager Scheduler';
    /**
     * @description Short delay that lets the initiating DML transaction commit before reconciliation starts.
     */
    private static final Integer IMMEDIATE_RUN_DELAY_SECONDS = 2;

    /**
     * @description Scheduled Apex entry point that delegates callout work to futureExecute.
     */
    global void execute(SchedulableContext context) {
        futureExecute(context == null ? null : String.valueOf(context.getTriggerId()));
    }

    /**
     * @description Performs one reconciliation run with callout permission and schedules the next one-time run.
     */
    @future(callout=true)
    public static void futureExecute(String currentTriggerId) {
        Datetime startedAt = System.now();
        Exception failure;
        try {
            new SandboxManagerReconciler(new SandboxToolingApiClient()).reconcileAllTemplates();
        } catch (Exception ex) {
            // The scheduler must keep running even when production is temporarily
            // unavailable or the Named Credential is not configured yet. Detailed
            // per-template failures are recorded by the reconciler when it reaches
            // that layer; infrastructure failures surface in AsyncApexJob history.
            failure = ex;
        } finally {
            SandboxManagerControl.recordRunResult(new SandboxManagerControl.RunResult(startedAt, System.now(), failure));
            rescheduleCurrentRun(currentTriggerId);
        }
    }

    /**
     * @description Ensures exactly one waiting or acquired Sandbox Manager scheduler job exists.
     */
    global static void ensureScheduled() {
        if (Test.isRunningTest()) {
            return;
        }
        abortLegacyScheduledJobs();
        if (!hasWaitingRun()) {
            scheduleInitialRun();
        }
    }

    /**
     * @description
     * Pulls the next reconciliation run forward after an action changes desired
     * production state.
     *
     * A waiting one-time job is replaced with a run a few seconds in the future,
     * which lets the current transaction commit before Scheduled Apex delegates
     * the production callouts to futureExecute. An already acquired job is left
     * alone because it is already starting reconciliation.
     */
    global static void requestRunSoon() {
        if (Test.isRunningTest()) {
            return;
        }
        abortLegacyScheduledJobs();

        List<CronTrigger> currentRuns = [
            SELECT Id, State, NextFireTime
            FROM CronTrigger
            WHERE CronJobDetail.Name = :JOB_NAME
            AND State IN ('WAITING', 'ACQUIRED')
            WITH SYSTEM_MODE ORDER BY NextFireTime ASC NULLS LAST
        ];
        Boolean acquiredRunExists = false;
        for (CronTrigger currentRun : currentRuns) {
            if (currentRun.State == 'ACQUIRED') {
                acquiredRunExists = true;
            }
        }

        Datetime requestedRunAt = System.now().addSeconds(IMMEDIATE_RUN_DELAY_SECONDS);
        Id waitingRunToKeep;
        for (CronTrigger currentRun : currentRuns) {
            if (currentRun.State != 'WAITING') {
                continue;
            }
            if (!acquiredRunExists && waitingRunToKeep == null &&
                currentRun.NextFireTime != null && currentRun.NextFireTime <= requestedRunAt) {
                waitingRunToKeep = currentRun.Id;
                continue;
            }
            System.abortJob(currentRun.Id);
        }
        if (acquiredRunExists || waitingRunToKeep != null) {
            return;
        }
        scheduleAt(requestedRunAt);
    }

    /**
     * @description Schedules the next normal reconciliation run using the control-record interval.
     */
    global static Id scheduleNextRun() {
        if (Test.isRunningTest()) {
            return null;
        }
        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();
        return scheduleAt(System.now().addMinutes(settings.schedulerIntervalMinutes));
    }

    /**
     * @description Returns true when the current org already has a waiting or acquired manager run.
     */
    private static Boolean hasWaitingRun() {
        return [
            SELECT COUNT()
            FROM CronTrigger
            WHERE CronJobDetail.Name = :JOB_NAME
            AND State IN ('WAITING', 'ACQUIRED') WITH SYSTEM_MODE] > 0;
    }

    /**
     * @description Aborts the current one-time trigger when possible and schedules its successor.
     */
    private static void rescheduleCurrentRun(String currentTriggerId) {
        if (Test.isRunningTest()) {
            return;
        }
        if (String.isBlank(currentTriggerId)) {
            scheduleNextRun();
            return;
        }
        try {
            System.abortJob(currentTriggerId);
        } catch (Exception ex) {
            // The scheduled trigger may already have completed by the time the
            // future method runs. Scheduling the next run is still the important
            // recovery action.
        }
        scheduleNextRun();
    }

    /**
     * @description Removes old one-time jobs from earlier scheduler implementations.
     */
    private static void abortLegacyScheduledJobs() {
        String reconciliationNamePattern = LEGACY_RECONCILIATION_PREFIX + '%';
        for (CronTrigger scheduledRun : [
            SELECT Id
            FROM CronTrigger
            WHERE CronJobDetail.Name LIKE :reconciliationNamePattern
            AND State IN ('WAITING', 'ACQUIRED') WITH SYSTEM_MODE]) {
            System.abortJob(scheduledRun.Id);
        }
    }

    /**
     * @description Schedules the bootstrap run after the configured initial delay.
     */
    private static Id scheduleInitialRun() {
        SandboxManagerControl.Settings settings = SandboxManagerControl.getSettings();
        return scheduleAt(System.now().addSeconds(settings.initialDelaySeconds));
    }

    /**
     * @description Schedules one run at an exact wall-clock time and records it on the control record.
     */
    private static Id scheduleAt(Datetime runAt) {
        try {
            Id jobId = System.schedule(JOB_NAME, cronFor(runAt), new SandboxManagerScheduler());
            SandboxManagerControl.recordScheduledRun(runAt);
            return jobId;
        } catch (Exception ex) {
            // Concurrent API calls can both observe "no waiting scheduler" before
            // either transaction commits its System.schedule() call. Salesforce
            // then raises a duplicate job-name exception for the slower
            // transaction. That exception is only possible because a job with
            // JOB_NAME is already active, so the desired state is already true
            // regardless of whether hasWaitingRun() has caught up yet - checking
            // it here just reintroduces the same race as a false negative.
            // runAt was this transaction's own request and was never actually
            // scheduled, so it must not be recorded: the transaction that won the
            // race already recorded its own (possibly quite different) runAt.
            if (isDuplicateScheduleException(ex)) {
                return null;
            }
            throw ex;
        }
    }

    /**
     * @description Detects Salesforce's duplicate scheduled-job errors across message variants.
     */
    private static Boolean isDuplicateScheduleException(Exception ex) {
        String message = ex == null ? null : ex.getMessage();
        return message != null
            && (
                message.contains('already scheduled')
                || message.contains('AKCRON_JOB_DETAIL')
                || message.contains('unique constraint')
            );
    }

    /**
     * @description Converts an absolute Datetime into the single-fire Cron expression Salesforce expects.
     */
    private static String cronFor(Datetime runAt) {
        return String.format(
            '{0} {1} {2} {3} {4} ? {5}',
            new List<String>{
                String.valueOf(runAt.second()),
                String.valueOf(runAt.minute()),
                String.valueOf(runAt.hour()),
                String.valueOf(runAt.day()),
                String.valueOf(runAt.month()),
                String.valueOf(runAt.year())
            }
        );
    }
}
