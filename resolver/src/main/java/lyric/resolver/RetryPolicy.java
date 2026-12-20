package lyric.resolver;

import com.fasterxml.jackson.databind.JsonNode;

/**
 * Bounded exponential backoff for transient download failures.
 *
 * <p>The delay before retry {@code n} is {@code baseDelayMs * 2^(n-1)} and never
 * more than {@code maxDelayMs}.  A server's {@code Retry-After} is honoured by
 * the transport's own retry, which the resolver caps at the same {@code maxDelayMs}.  A request may override the defaults through its
 * optional {@code "retry"} object (the tests use it to run without waiting).
 */
final class RetryPolicy {
    static final int DEFAULT_MAX_ATTEMPTS = 5;
    static final long DEFAULT_BASE_DELAY_MS = 2_000;
    static final long DEFAULT_MAX_DELAY_MS = 60_000;

    final int maxAttempts;
    final long baseDelayMs;
    final long maxDelayMs;

    RetryPolicy(int maxAttempts, long baseDelayMs, long maxDelayMs) {
        if (maxAttempts < 1) {
            throw new IllegalArgumentException("maxAttempts must be >= 1");
        }
        if (baseDelayMs < 0 || maxDelayMs < 0) {
            throw new IllegalArgumentException("delays must be >= 0");
        }
        this.maxAttempts = maxAttempts;
        this.baseDelayMs = baseDelayMs;
        this.maxDelayMs = maxDelayMs;
    }

    static RetryPolicy fromRequest(JsonNode retry) {
        return new RetryPolicy(
            retry.path("maxAttempts").asInt(DEFAULT_MAX_ATTEMPTS),
            retry.path("baseDelayMs").asLong(DEFAULT_BASE_DELAY_MS),
            retry.path("maxDelayMs").asLong(DEFAULT_MAX_DELAY_MS));
    }

    /** Milliseconds to wait after failed attempt {@code attempt} (1-based). */
    long delayMs(int attempt) {
        long backoff = baseDelayMs;
        for (int i = 1; i < attempt && backoff < maxDelayMs; i++) {
            backoff *= 2;
        }
        return Math.min(backoff, maxDelayMs);
    }
}
