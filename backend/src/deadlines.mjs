export const accountIdleMs = 365 * 24 * 60 * 60 * 1000;

// A pending account has a fixed deadline, regardless of recent activity.
// Evaluate this in the same D1 statement as each protected read or write.
export const accountDeadline = `COALESCE(verification_deadline, last_active_at + ${accountIdleMs})`;
