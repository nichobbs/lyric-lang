package lyric.resolver;

/** A resolution that failed for good; the message names the coordinate and the HTTP status. */
final class ResolutionFailure extends Exception {
    private static final long serialVersionUID = 1L;

    ResolutionFailure(String message, Throwable cause) {
        super(message, cause);
    }
}
