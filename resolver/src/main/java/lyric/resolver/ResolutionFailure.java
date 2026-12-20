package lyric.resolver;

/** A resolution that failed for good; the message names the coordinate and the HTTP status. */
final class ResolutionFailure extends Exception {
    /** True when every transfer failure was transient (retries, then a fallback mirror, can help). */
    private static final long serialVersionUID = 1L;

    final boolean transientOnly;

    ResolutionFailure(String message, Throwable cause) {
        this(message, cause, false);
    }

    ResolutionFailure(String message, Throwable cause, boolean transientOnly) {
        super(message, cause);
        this.transientOnly = transientOnly;
    }
}
