/**
 * @description
 * Single home for Salesforce sandbox license-type knowledge.
 *
 * Production reports LicenseType in several label variants (for example
 * DEVELOPER, Developer Pro, PARTIAL_COPY_SANDBOX). Capacity buckets, minimum
 * refresh intervals, and refresh scheduling all depend on the same normalized
 * license family, so the mapping lives here instead of being repeated per class.
 */
public with sharing class SandboxLicenseTypes {
    /**
     * @description Safety delay added after a refresh completion before the next refresh becomes due.
     */
    public static final Integer REFRESH_SAFETY_BUFFER_HOURS = 1;

    /**
     * @description Normalizes Tooling API license type labels to the package's four capacity buckets.
     */
    public static String normalize(String licenseType) {
        if (String.isBlank(licenseType)) {
            return null;
        }
        String normalized = licenseType.trim().toUpperCase().replace('-', '_').replace(' ', '_');
        while (normalized.contains('__')) {
            normalized = normalized.replace('__', '_');
        }
        if (normalized == 'DEVELOPERPRO' || normalized == 'DEVELOPER_PRO_SANDBOX') {
            return 'DEVELOPER_PRO';
        }
        if (normalized == 'DEVELOPER_SANDBOX') {
            return 'DEVELOPER';
        }
        if (normalized == 'PARTIAL_COPY' || normalized == 'PARTIAL_COPY_SANDBOX') {
            return 'PARTIAL';
        }
        if (normalized == 'FULL_SANDBOX') {
            return 'FULL';
        }
        return normalized;
    }

    /**
     * @description
     * Returns the minimum refresh interval Salesforce enforces for a license
     * family (Developer/Developer Pro 1 day, Partial Copy 5 days, Full 29 days),
     * or null when the license family is unknown.
     */
    public static Integer minimumRefreshIntervalDays(String licenseType) {
        String normalized = normalize(licenseType);
        if (normalized == 'DEVELOPER' || normalized == 'DEVELOPER_PRO') {
            return 1;
        }
        if (normalized == 'PARTIAL') {
            return 5;
        }
        if (normalized == 'FULL') {
            return 29;
        }
        return null;
    }

    /**
     * @description Applies the greater of the configured refresh days and Salesforce's minimum interval.
     */
    public static Integer effectiveRefreshIntervalDays(Decimal refreshEveryDays, String licenseType) {
        Integer configuredDays = refreshEveryDays == null || refreshEveryDays <= 0 ? 1 : refreshEveryDays.intValue();
        Integer minimumDays = minimumRefreshIntervalDays(licenseType);
        return minimumDays == null || configuredDays >= minimumDays ? configuredDays : minimumDays;
    }

    /**
     * @description Calculates the next scheduled refresh timestamp including the safety buffer.
     */
    public static Datetime nextRefreshAt(Datetime baseTime, Decimal refreshEveryDays, String licenseType) {
        Integer days = effectiveRefreshIntervalDays(refreshEveryDays, licenseType);
        return baseTime.addDays(days).addHours(REFRESH_SAFETY_BUFFER_HOURS);
    }
}
