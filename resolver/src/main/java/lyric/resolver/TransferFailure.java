package lyric.resolver;

import org.eclipse.aether.resolution.ArtifactResult;
import org.eclipse.aether.resolution.DependencyResolutionException;
import org.eclipse.aether.transfer.ArtifactNotFoundException;
import org.eclipse.aether.transfer.ArtifactTransferException;
import org.eclipse.aether.transfer.ChecksumFailureException;
import org.eclipse.aether.spi.connector.transport.http.HttpTransporterException;

import java.io.EOFException;
import java.io.IOException;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.util.ArrayList;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;

/**
 * One failed artifact or POM transfer: what was being fetched, from where, and
 * the HTTP status when the server answered.  Decides whether a retry can help.
 */
final class TransferFailure {
    final String coordinate;
    final String repository;
    /** The HTTP status, or -1 when the failure was not an HTTP answer. */
    final int status;
    final Throwable cause;

    private TransferFailure(String coordinate, String repository, int status, Throwable cause) {
        this.coordinate = coordinate;
        this.repository = repository;
        this.status = status;
        this.cause = cause;
    }

    /** Rate limiting, server errors, and connections that dropped or timed out. */
    boolean isTransient() {
        if (status >= 0) {
            return isTransientStatus(status);
        }
        return !(cause instanceof ChecksumFailureException)
            && !(cause instanceof ArtifactNotFoundException)
            && hasTransientIoCause(cause);
    }

    static boolean isTransientStatus(int status) {
        return status == 429 || status == 500 || status == 502 || status == 503 || status == 504;
    }

    private static boolean hasTransientIoCause(Throwable t) {
        Set<Throwable> seen = java.util.Collections.newSetFromMap(new IdentityHashMap<>());
        for (Throwable c = t; c != null && seen.add(c); c = c.getCause()) {
            if (c instanceof ChecksumFailureException) {
                return false;
            }
            if (c instanceof SocketException
                    || c instanceof SocketTimeoutException
                    || c instanceof EOFException
                    || c instanceof org.apache.http.NoHttpResponseException
                    || c instanceof org.apache.http.conn.ConnectTimeoutException) {
                return true;
            }
        }
        return false;
    }

    String describe() {
        String what = coordinate + " from " + repository;
        if (status >= 0) {
            return "cannot download " + what + ": HTTP " + status + " " + reason(status);
        }
        Throwable root = cause;
        while (root.getCause() != null && root.getCause() != root) {
            root = root.getCause();
        }
        return "cannot download " + what + ": " + root.getClass().getSimpleName()
            + (root.getMessage() == null ? "" : " (" + root.getMessage() + ")");
    }

    private static String reason(int status) {
        switch (status) {
            case 401: return "Unauthorized";
            case 403: return "Forbidden";
            case 404: return "Not Found";
            case 429: return "Too Many Requests";
            case 500: return "Internal Server Error";
            case 502: return "Bad Gateway";
            case 503: return "Service Unavailable";
            case 504: return "Gateway Timeout";
            default: return "";
        }
    }

    /** Every transfer failure in {@code ex}'s result and cause chain. */
    static List<TransferFailure> collect(DependencyResolutionException ex) {
        List<Throwable> roots = new ArrayList<>();
        roots.add(ex);
        if (ex.getResult() != null) {
            roots.addAll(ex.getResult().getCollectExceptions());
            for (ArtifactResult r : ex.getResult().getArtifactResults()) {
                roots.addAll(r.getExceptions());
            }
        }
        List<TransferFailure> out = new ArrayList<>();
        Set<Throwable> seen = java.util.Collections.newSetFromMap(new IdentityHashMap<>());
        for (Throwable root : roots) {
            walk(root, seen, out);
        }
        return out;
    }

    private static void walk(Throwable t, Set<Throwable> seen, List<TransferFailure> out) {
        if (t == null || !seen.add(t)) {
            return;
        }
        if (t instanceof ArtifactTransferException) {
            ArtifactTransferException ate = (ArtifactTransferException) t;
            int status = -1;
            for (Throwable c = t; c != null; c = c.getCause()) {
                if (c instanceof HttpTransporterException) {
                    status = ((HttpTransporterException) c).getStatusCode();
                    break;
                }
            }
            if (status < 0 && t instanceof ArtifactNotFoundException) {
                status = 404;
            }
            String coordinate = ate.getArtifact() == null ? "(unknown artifact)" : ate.getArtifact().toString();
            String repo = ate.getRepository() == null
                ? "(unknown repository)"
                : ate.getRepository().getId() + " (" + ate.getRepository().getUrl() + ")";
            out.add(new TransferFailure(coordinate, repo, status, t));
            return;
        }
        for (Throwable s : t.getSuppressed()) {
            walk(s, seen, out);
        }
        if (t instanceof org.eclipse.aether.collection.DependencyCollectionException) {
            var result = ((org.eclipse.aether.collection.DependencyCollectionException) t).getResult();
            if (result != null) {
                for (Exception e : result.getExceptions()) {
                    walk(e, seen, out);
                }
            }
        }
        walk(t.getCause(), seen, out);
    }

    static String summary(List<TransferFailure> failures) {
        return failures.stream().map(TransferFailure::describe).distinct().collect(Collectors.joining("; "));
    }

    /** The message of a resolution that is giving up after {@code attempts} tries. */
    static String describe(DependencyResolutionException ex, List<TransferFailure> failures, int attempts) {
        if (failures.isEmpty()) {
            return "lyric-resolver: dependency resolution failed: " + ex.getMessage();
        }
        boolean transientOnly = failures.stream().allMatch(TransferFailure::isTransient);
        String tries = attempts == 1 ? "" : " (after " + attempts + " attempts)";
        return "lyric-resolver: " + summary(failures) + (transientOnly ? tries : "");
    }
}
