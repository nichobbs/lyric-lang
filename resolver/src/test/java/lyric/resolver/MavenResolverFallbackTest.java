package lyric.resolver;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.stream.Stream;

import static org.junit.jupiter.api.Assertions.*;

/**
 * The resolver's fallback mirror, against two local stub repositories: the
 * first stands for Maven Central, the second for its mirror.  Checksums are
 * verified for both, and a mismatch is never accepted.
 */
class MavenResolverFallbackTest {
    private static final ObjectMapper JSON = new ObjectMapper();

    private StubRepository central;
    private StubRepository mirror;

    @TempDir
    Path tmp;

    @BeforeEach
    void start() throws Exception {
        central = new StubRepository();
        mirror = new StubRepository();
    }

    @AfterEach
    void stop() {
        central.stop();
        mirror.stop();
    }

    private JsonNode request(String artifact, String fallbacks) throws Exception {
        String json = "{\"coordinates\":[{\"group\":\"test.stub\",\"artifact\":\"" + artifact
            + "\",\"version\":\"1.0\"}],\"repositories\":[\"central\"],"
            + "\"centralUrl\":\"" + central.url() + "\","
            + (fallbacks == null ? "" : "\"fallbackRepositories\":" + fallbacks + ",")
            + "\"cacheDir\":\"" + tmp.resolve("m2").toString().replace("\\", "\\\\") + "\","
            + "\"outputDir\":\"" + tmp.resolve("out").toString().replace("\\", "\\\\") + "\","
            + "\"retry\":{\"maxAttempts\":2,\"baseDelayMs\":10,\"maxDelayMs\":50}}";
        return JSON.readTree(json);
    }

    private static String resolve(JsonNode req) throws Exception {
        return MavenResolver.resolve(req, RetryPolicy.fromRequest(req.path("retry")));
    }

    private boolean anyJarUnder(Path dir) throws Exception {
        if (!Files.exists(dir)) {
            return false;
        }
        try (Stream<Path> files = Files.walk(dir)) {
            return files.anyMatch(f -> f.getFileName().toString().endsWith(".jar"));
        }
    }

    @Test
    void centralRateLimitedThroughoutFallsBackToTheMirror() throws Exception {
        central.alwaysStatus = 429;
        JsonNode req = request("demo", "[\"" + mirror.url() + "\"]");
        JsonNode result = JSON.readTree(resolve(req));
        assertEquals(1, result.size());
        assertEquals("demo", result.get(0).get("artifact").asText());
        assertTrue(central.hitsOn("demo-1.0.pom") >= 1, "Central was asked first");
        assertEquals(1, mirror.hitsOn("demo-1.0.jar"), "the jar came from the mirror");
        assertTrue(Files.exists(tmp.resolve("out").resolve("demo-1.0.jar")));
    }

    @Test
    void anArtifactFetchedFromTheMirrorSatisfiesALaterRequestForCentral() throws Exception {
        central.alwaysStatus = 429;
        JsonNode req = request("demo", "[\"" + mirror.url() + "\"]");
        resolve(req);
        central.hits.clear();
        mirror.hits.clear();
        resolve(req);
        assertEquals(0, central.hitsOn("demo-1.0.pom") + central.hitsOn("demo-1.0.jar"));
        assertEquals(0, mirror.hitsOn("demo-1.0.pom") + mirror.hitsOn("demo-1.0.jar"));
    }

    @Test
    void aMirrorChecksumMismatchIsNeverAccepted() throws Exception {
        central.alwaysStatus = 429;
        mirror.corruptChecksum.add(StubRepository.JAR_PATH);
        JsonNode req = request("demo", "[\"" + mirror.url() + "\"]");
        ResolutionFailure failure = assertThrows(ResolutionFailure.class, () -> resolve(req));
        assertTrue(failure.getMessage().toLowerCase().contains("checksum"), failure.getMessage());
        assertFalse(anyJarUnder(tmp.resolve("out")), "no jar is handed out");
        assertFalse(anyJarUnder(tmp.resolve("m2")), "no jar is kept in the local repository");
    }

    @Test
    void aCentralChecksumMismatchFailsAtOnceAndDoesNotFallBack() throws Exception {
        central.corruptChecksum.add(StubRepository.JAR_PATH);
        JsonNode req = request("demo", "[\"" + mirror.url() + "\"]");
        ResolutionFailure failure = assertThrows(ResolutionFailure.class, () -> resolve(req));
        assertTrue(failure.getMessage().toLowerCase().contains("checksum"), failure.getMessage());
        assertEquals(0, mirror.hitsOn("demo-1.0.jar"), "a mismatch is not a transient failure");
        assertFalse(anyJarUnder(tmp.resolve("m2")));
    }

    @Test
    void aPermanentFailureDoesNotFallBack() throws Exception {
        JsonNode req = request("absent", "[\"" + mirror.url() + "\"]");
        ResolutionFailure failure = assertThrows(ResolutionFailure.class, () -> resolve(req));
        assertTrue(failure.getMessage().contains("HTTP 404"), failure.getMessage());
        assertEquals(0, mirror.hitsOn("absent-1.0.pom"));
    }

    @Test
    void anEmptyFallbackListFailsAfterTheRetries() throws Exception {
        central.alwaysStatus = 503;
        JsonNode req = request("demo", "[]");
        ResolutionFailure failure = assertThrows(ResolutionFailure.class, () -> resolve(req));
        assertTrue(failure.getMessage().contains("HTTP 503"), failure.getMessage());
        assertTrue(failure.getMessage().contains("after 2 attempts"), failure.getMessage());
        assertEquals(0, mirror.hitsOn("demo-1.0.pom"));
    }

    @Test
    void whenTheMirrorFailsToo_theMessageNamesBoth() throws Exception {
        central.alwaysStatus = 429;
        mirror.alwaysStatus = 503;
        JsonNode req = request("demo", "[\"" + mirror.url() + "\"]");
        ResolutionFailure failure = assertThrows(ResolutionFailure.class, () -> resolve(req));
        assertTrue(failure.getMessage().contains("HTTP 429"), failure.getMessage());
        assertTrue(failure.getMessage().contains("HTTP 503"), failure.getMessage());
        assertTrue(failure.getMessage().contains(central.url()), failure.getMessage());
        assertTrue(failure.getMessage().contains(mirror.url()), failure.getMessage());
    }

    @Test
    void theNextMirrorIsTriedWhenTheFirstOneFails() throws Exception {
        central.alwaysStatus = 429;
        mirror.alwaysStatus = 503;
        StubRepository second = new StubRepository();
        try {
            JsonNode req = request("demo", "[\"" + mirror.url() + "\",\"" + second.url() + "\"]");
            JsonNode result = JSON.readTree(resolve(req));
            assertEquals(1, result.size());
            assertEquals(1, second.hitsOn("demo-1.0.jar"));
        } finally {
            second.stop();
        }
    }

    @Test
    void anExtraRepositoryOnlyRequestHasNoFallback() throws Exception {
        central.alwaysStatus = 429;
        String json = "{\"coordinates\":[{\"group\":\"test.stub\",\"artifact\":\"demo\",\"version\":\"1.0\"}],"
            + "\"repositories\":[\"" + central.url() + "\"],"
            + "\"fallbackRepositories\":[\"" + mirror.url() + "\"],"
            + "\"cacheDir\":\"" + tmp.resolve("m2").toString().replace("\\", "\\\\") + "\","
            + "\"outputDir\":\"" + tmp.resolve("out").toString().replace("\\", "\\\\") + "\","
            + "\"retry\":{\"maxAttempts\":2,\"baseDelayMs\":10,\"maxDelayMs\":50}}";
        JsonNode req = JSON.readTree(json);
        assertThrows(ResolutionFailure.class, () -> resolve(req));
        assertEquals(0, mirror.hitsOn("demo-1.0.pom"), "only the central repository has mirrors");
    }
}
