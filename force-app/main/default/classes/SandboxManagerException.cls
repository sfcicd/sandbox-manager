/**
 * @description
 * Domain exception for predictable Sandbox Manager failures.
 *
 * Throw this for user-facing validation and integration errors that should be
 * returned through REST, LWC, or CLI commands without exposing low-level details.
 */
public class SandboxManagerException extends Exception {
}