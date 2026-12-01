package lyric.resolver;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpServer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.ByteArrayOutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.jar.JarEntry;
import java.util.jar.JarOutputStream;

import static org.junit.jupiter.api.Assertions.*;

/**
 * The resolver against a local stub Maven repository that answers with
 * rate-limit and server errors, so retry, backoff and the failure messages are
 * exercised without Maven Central.
 */
class MavenResolverRetryTest {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final String POM =
        "<project xmlns=\"http://maven.apache.org/POM/4.0.0\"><modelVersion>4.0.0</modelVersion>"
        + "<groupId>test.stub</groupId><artifactId>demo</artifactId><version>1.0</version></project>";

    private HttpServer server;
    private byte[] jar;
    /** Requests seen per path. */
    private final Map<String, AtomicInteger> hits = new ConcurrentHashMap<>();
    /** Statuses to answer with, in order, per path, before serving the real file. */
    private final Map<String, List<Integer>> scripted = new ConcurrentHashMap<>();
    private final Map<String, String> retryAfter = new ConcurrentHashMap<>();

    @TempDir
    Path tmp;

    @BeforeEach
    void startStub() throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try (JarOutputStream jos = new JarOutputStream(bytes)) {
            jos.putNextEntry(new JarEntry("META-INF/stub.txt"));
            jos.write("stub".getBytes(StandardCharsets.UTF_8));
            jos.closeEntry();
        }
        jar = bytes.toByteArray();
        server = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
        server.createContext("/", exchange -> {
            String path = exchange.getRequestURI().getPath();
            hits.computeIfAbsent(path, p -> new AtomicInteger()).incrementAndGet();
            byte[] body = null;
            if (path.endsWith("/demo-1.0.pom")) {
                body = POM.getBytes(StandardCharsets.UTF_8);
            } else if (path.endsWith("/demo-1.0.jar")) {
                body = jar;
            }
            List<Integer> script = scripted.get(path);
            int status;
            synchronized (this) {
                status = script != null && !script.isEmpty() ? script.remove(0) : (body == null ? 404 : 200);
            }
            if (status != 200) {
                String ra = retryAfter.get(path);
                if (ra != null) {
                    exchange.getResponseHeaders().add("Retry-After", ra);
                }
                exchange.sendResponseHeaders(status, -1);
            } else {
                exchange.sendResponseHeaders(200, body.length);
                exchange.getResponseBody().write(body);
            }
            exchange.close();
        });
        server.start();
    }

    @AfterEach
    void stopStub() {
        server.stop(0);
    }

    private JsonNode request(String artifact, int maxAttempts) throws Exception {
        String url = "http://127.0.0.1:" + server.getAddress().getPort() + "/";
        String json = "{\"coordinates\":[{\"group\":\"test.stub\",\"artifact\":\"" + artifact
            + "\",\"version\":\"1.0\"}],\"repositories\":[\"" + url + "\"],"
            + "\"cacheDir\":\"" + tmp.resolve("m2").toString().replace("\\", "\\\\") + "\","
            + "\"outputDir\":\"" + tmp.resolve("out").toString().replace("\\", "\\\\") + "\","
            + "\"retry\":{\"maxAttempts\":" + maxAttempts + ",\"baseDelayMs\":10,\"maxDelayMs\":50}}";
        return JSON.readTree(json);
    }

    private int hitsOn(String suffix) {
        return hits.entrySet().stream()
            .filter(e -> e.getKey().endsWith(suffix))
            .mapToInt(e -> e.getValue().get())
            .sum();
    }

    private static final String JAR_PATH = "/test/stub/demo/1.0/demo-1.0.jar";

    @Test
    void rateLimitedDownloadSucceedsAfterRetry() throws Exception {
        scripted.put(JAR_PATH, new ArrayList<>(List.of(429, 429)));
        retryAfter.put(JAR_PATH, "0");
        JsonNode req = request("demo", 5);
        JsonNode result = JSON.readTree(MavenResolver.resolve(req, RetryPolicy.fromRequest(req.path("retry"))));
        assertEquals(1, result.size());
        assertEquals("demo", result.get(0).get("artifact").asText());
        assertTrue(hitsOn("demo-1.0.jar") >= 3, "the jar was requested again after each 429");
    }

    @Test
    void warmLocalRepositoryMakesNoRequests() throws Exception {
        JsonNode req = request("demo", 5);
        MavenResolver.resolve(req, RetryPolicy.fromRequest(req.path("retry")));
        hits.clear();
        MavenResolver.resolve(req, RetryPolicy.fromRequest(req.path("retry")));
        assertEquals(0, hitsOn("demo-1.0.jar"));
        assertEquals(0, hitsOn("demo-1.0.pom"));
    }

    @Test
    void exhaustedRetriesNameTheCoordinateAndStatus() throws Exception {
        scripted.put(JAR_PATH, new ArrayList<>(List.of(503, 503, 503, 503, 503, 503, 503, 503, 503, 503, 503, 503)));
        JsonNode req = request("demo", 3);
        ResolutionFailure failure = assertThrows(ResolutionFailure.class,
            () -> MavenResolver.resolve(req, RetryPolicy.fromRequest(req.path("retry"))));
        assertTrue(failure.getMessage().contains("test.stub:demo:jar:1.0"), failure.getMessage());
        assertTrue(failure.getMessage().contains("HTTP 503"), failure.getMessage());
        assertTrue(failure.getMessage().contains("after 3 attempts"), failure.getMessage());
    }

    @Test
    void missingArtifactFailsAtOnceWithoutRetry() throws Exception {
        JsonNode req = request("absent", 5);
        ResolutionFailure failure = assertThrows(ResolutionFailure.class,
            () -> MavenResolver.resolve(req, RetryPolicy.fromRequest(req.path("retry"))));
        assertTrue(failure.getMessage().contains("test.stub:absent"), failure.getMessage());
        assertTrue(failure.getMessage().contains("HTTP 404"), failure.getMessage());
        assertFalse(failure.getMessage().contains("attempts"), failure.getMessage());
        assertEquals(1, hitsOn("absent-1.0.pom"), "a 404 is not retried");
    }

    @Test
    void backoffDoublesAndIsCapped() {
        RetryPolicy p = new RetryPolicy(6, 100, 500);
        assertEquals(100, p.delayMs(1));
        assertEquals(200, p.delayMs(2));
        assertEquals(400, p.delayMs(3));
        assertEquals(500, p.delayMs(4));
        assertEquals(500, p.delayMs(5));
    }

    @Test
    void statusClassification() {
        for (int s : new int[] {429, 500, 502, 503, 504}) {
            assertTrue(TransferFailure.isTransientStatus(s), "status " + s);
        }
        for (int s : new int[] {400, 401, 403, 404, 410, 501}) {
            assertFalse(TransferFailure.isTransientStatus(s), "status " + s);
        }
    }
}
