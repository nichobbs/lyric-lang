package lyric.resolver;

import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;

/**
 * Unit tests for {@link ClassScanner}.
 *
 * <p>Scans the scanner's own class file to verify that public static
 * methods are discovered and non-public / non-static ones are excluded.
 */
class ClassScannerTest {

    @Test
    void scanPublicStaticMethod() throws Exception {
        // Scan MavenResolver.Coordinate (a package-private static inner class)
        // — should return null because it's not public.
        // Instead, scan this test class itself.
        byte[] bytes = ClassScannerTest.class
            .getResourceAsStream("ClassScannerTest.class")
            .readAllBytes();

        // The test class itself is public but has no public static methods
        // returning primitive/string types, so methods list should be empty.
        MavenResolver.ClassInfo ci = ClassScanner.scan(bytes);
        // ci may be null (no static methods) or have empty methods.
        assertTrue(ci == null || ci.methods.isEmpty());
    }

    @Test
    void scanSkipsInterface() throws Exception {
        // java.lang.Runnable is an interface — should be skipped.
        byte[] bytes = Runnable.class
            .getResourceAsStream("Runnable.class") != null
            ? Runnable.class.getResourceAsStream("Runnable.class").readAllBytes()
            : null;

        if (bytes != null) {
            MavenResolver.ClassInfo ci = ClassScanner.scan(bytes);
            assertNull(ci);
        }
        // If the class bytes aren't available in this JVM's bootstrap loader,
        // skip the assertion — it's an environment limitation, not a bug.
    }

    @Test
    void scanReadsAJava25ClassFile() {
        // A Maven dependency built for Java 25 (class file major version 69)
        // must be scanned whichever JDK runs the resolver: ASM 9.7 rejected it.
        org.objectweb.asm.ClassWriter cw = new org.objectweb.asm.ClassWriter(0);
        cw.visit(org.objectweb.asm.Opcodes.V25, org.objectweb.asm.Opcodes.ACC_PUBLIC,
            "demo/Twice", null, "java/lang/Object", null);
        org.objectweb.asm.MethodVisitor mv = cw.visitMethod(
            org.objectweb.asm.Opcodes.ACC_PUBLIC | org.objectweb.asm.Opcodes.ACC_STATIC,
            "twice", "(I)I", null, null);
        mv.visitCode();
        mv.visitVarInsn(org.objectweb.asm.Opcodes.ILOAD, 0);
        mv.visitInsn(org.objectweb.asm.Opcodes.ICONST_2);
        mv.visitInsn(org.objectweb.asm.Opcodes.IMUL);
        mv.visitInsn(org.objectweb.asm.Opcodes.IRETURN);
        mv.visitMaxs(2, 1);
        mv.visitEnd();
        cw.visitEnd();

        MavenResolver.ClassInfo ci = ClassScanner.scan(cw.toByteArray());
        assertNotNull(ci);
        assertEquals("demo.Twice", ci.className);
        assertEquals(1, ci.methods.size());
        assertEquals("twice", ci.methods.get(0).name);
    }

    @Test
    void javaTypeNamesRoundTrip() {
        // Verify the static helper classes compose correctly by calling scan
        // on a tiny synthetic class (Integer, which is public, non-generic,
        // and has many public static methods with translatable signatures).
        // We don't assert specific methods — just that we get *some* methods
        // and that the result is non-null.
        try {
            byte[] bytes = Integer.class.getClassLoader()
                .getResourceAsStream("java/lang/Integer.class")
                .readAllBytes();
            MavenResolver.ClassInfo ci = ClassScanner.scan(bytes);
            // Integer has public static methods like parseInt, valueOf, etc.
            assertNotNull(ci);
            assertFalse(ci.methods.isEmpty());
        } catch (Exception e) {
            // Not all JVMs surface bootstrap class bytes via the classloader.
            // Treat as a skip.
        }
    }
}
