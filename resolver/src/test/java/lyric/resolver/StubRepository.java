package lyric.resolver;

import com.sun.net.httpserver.HttpServer;

import java.io.ByteArrayOutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.jar.JarEntry;
import java.util.jar.JarOutputStream;

/**
 * A local Maven repository serving {@code test.stub:demo:1.0} (a POM and a jar,
 * each with its {@code .sha1}) that can be told to answer with rate-limit and
 * server errors or with a wrong checksum, so the resolver's retry, fallback and
 * checksum handling run without Maven Central.
 */
final class StubRepository {
    static final String POM =
        "<project xmlns=\"http://maven.apache.org/POM/4.0.0\"><modelVersion>4.0.0</modelVersion>"
        + "<groupId>test.stub</groupId><artifactId>demo</artifactId><version>1.0</version></project>";
    static final String JAR_PATH = "/test/stub/demo/1.0/demo-1.0.jar";

    private final HttpServer server;
    private final byte[] jar;
    /** Requests seen per path. */
    final Map<String, AtomicInteger> hits = new ConcurrentHashMap<>();
    /** Statuses to answer with, in order, per path, before serving the real file. */
    final Map<String, List<Integer>> scripted = new ConcurrentHashMap<>();
    final Map<String, String> retryAfter = new ConcurrentHashMap<>();
    /** Paths whose {@code .sha1} is answered with a digest of other bytes. */
    final Set<String> corruptChecksum = new HashSet<>();
    /** When set, every request is answered with this status. */
    volatile int alwaysStatus = 0;

    StubRepository() throws Exception {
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
            byte[] body = bodyFor(path);
            List<Integer> script = scripted.get(path);
            int status;
            synchronized (this) {
                if (alwaysStatus != 0) {
                    status = alwaysStatus;
                } else {
                    status = script != null && !script.isEmpty() ? script.remove(0) : (body == null ? 404 : 200);
                }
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

    private byte[] bodyFor(String path) {
        if (path.endsWith(".sha1")) {
            String artifact = path.substring(0, path.length() - ".sha1".length());
            byte[] content = bodyFor(artifact);
            if (content == null) {
                return null;
            }
            if (corruptChecksum.contains(artifact)) {
                content = "not the artifact".getBytes(StandardCharsets.UTF_8);
            }
            try {
                return hex(MessageDigest.getInstance("SHA-1").digest(content)).getBytes(StandardCharsets.UTF_8);
            } catch (java.security.NoSuchAlgorithmException e) {
                throw new IllegalStateException(e);
            }
        }
        if (path.endsWith("/demo-1.0.pom")) {
            return POM.getBytes(StandardCharsets.UTF_8);
        }
        if (path.endsWith("/demo-1.0.jar")) {
            return jar;
        }
        return null;
    }

    private static String hex(byte[] digest) {
        StringBuilder sb = new StringBuilder();
        for (byte b : digest) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }

    String url() {
        return "http://127.0.0.1:" + server.getAddress().getPort() + "/";
    }

    void script(String path, Integer... statuses) {
        scripted.put(path, new ArrayList<>(List.of(statuses)));
    }

    int hitsOn(String suffix) {
        return hits.entrySet().stream()
            .filter(e -> e.getKey().endsWith(suffix))
            .mapToInt(e -> e.getValue().get())
            .sum();
    }

    void stop() {
        server.stop(0);
    }
}
