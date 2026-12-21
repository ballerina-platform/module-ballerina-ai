/*
 * Copyright (c) 2026, WSO2 LLC. (http://www.wso2.com).
 *
 * WSO2 LLC. licenses this file to you under the Apache License,
 * Version 2.0 (the "License"); you may not use this file except
 * in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing,
 * software distributed under the License is distributed on an
 * "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
 * KIND, either express or implied. See the License for the
 * specific language governing permissions and limitations
 * under the License.
 */

package io.ballerina.stdlib.ai;

import org.testng.Assert;
import org.testng.annotations.AfterMethod;
import org.testng.annotations.BeforeMethod;
import org.testng.annotations.DataProvider;
import org.testng.annotations.Test;

import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.jar.JarEntry;
import java.util.jar.JarOutputStream;
import java.util.stream.Stream;

/**
 * Tests that packaged skill files are listed and read from a single class-path entry.
 */
public class SkillUtilsTest {

    private static final String SKILL_DIR = "p/a/skills/x";
    private static final String SKILLS_DIR = "p/a/skills";

    private String classPath;
    private Path tempDir;

    @BeforeMethod
    public void setUp() throws IOException {
        classPath = System.getProperty("java.class.path");
        tempDir = Files.createTempDirectory("skill-utils-test");
    }

    @AfterMethod(alwaysRun = true)
    public void tearDown() throws IOException {
        System.setProperty("java.class.path", classPath);
        try (Stream<Path> paths = Files.walk(tempDir)) {
            for (Path path : paths.sorted(Comparator.reverseOrder()).toList()) {
                Files.delete(path);
            }
        }
    }

    @Test
    public void testOnlyFirstJarIsListedAndRead() throws IOException {
        Path first = jar("first.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "first skill",
                "resources/" + SKILL_DIR + "/references/rules.md", "first rules"));
        Path second = jar("second.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "second skill",
                "resources/" + SKILL_DIR + "/references/rules.md", "second rules"));
        setClassPath(first, second);

        Assert.assertEquals(SkillUtils.listFiles(SKILLS_DIR), List.of("x/SKILL.md", "x/references/rules.md"));
        Assert.assertEquals(read(SKILL_DIR, "SKILL.md"), "first skill");
        Assert.assertEquals(read(SKILL_DIR, "references/rules.md"), "first rules");
    }

    @Test
    public void testLaterJarCannotAddFiles() throws IOException {
        Path first = jar("first.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "first skill"));
        Path second = jar("second.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "second skill",
                "resources/" + SKILL_DIR + "/references/extra.md", "injected",
                "resources/" + SKILLS_DIR + "/y/SKILL.md", "injected skill"));
        setClassPath(first, second);

        Assert.assertEquals(SkillUtils.listFiles(SKILLS_DIR), List.of("x/SKILL.md"));
        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR), List.of("SKILL.md"));
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "references/extra.md"));
    }

    @Test
    public void testEntryWithoutFilesIsSkipped() throws IOException {
        Path other = jar("other.jar", Map.of("resources/q/SKILL.md", "other"));
        Path skill = jar("skill.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "skill"));
        setClassPath(other, skill);

        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR), List.of("SKILL.md"));
        Assert.assertEquals(read(SKILL_DIR, "SKILL.md"), "skill");
    }

    @Test
    public void testDirectoryEntryGivesSlashSeparatedNames() throws IOException {
        Path classes = tempDir.resolve("classes");
        write(classes.resolve("resources/p/a/skills/x/SKILL.md"), "dir skill");
        write(classes.resolve("resources/p/a/skills/x/references/rules.md"), "dir rules");
        Path later = jar("later.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "jar skill"));
        setClassPath(classes, later);

        Assert.assertEquals(SkillUtils.listFiles(SKILLS_DIR), List.of("x/SKILL.md", "x/references/rules.md"));
        Assert.assertEquals(read(SKILL_DIR, "references/rules.md"), "dir rules");
        Assert.assertEquals(read(SKILL_DIR, "SKILL.md"), "dir skill");
    }

    @Test
    public void testDirectoryEntryDoesNotFollowLinksOutOfTheEntry() throws IOException {
        Path outside = tempDir.resolve("outside");
        write(outside.resolve("secret.md"), "secret");
        Path classes = tempDir.resolve("classes");
        Path skill = classes.resolve("resources/p/a/skills/x");
        write(skill.resolve("SKILL.md"), "dir skill");
        write(skill.resolve("references/rules.md"), "dir rules");
        try {
            Files.createSymbolicLink(skill.resolve("references/secret.md"), outside.resolve("secret.md"));
            Files.createSymbolicLink(skill.resolve("assets"), outside);
            Files.createSymbolicLink(skill.resolve("references/alias.md"), skill.resolve("references/rules.md"));
        } catch (UnsupportedOperationException | IOException e) {
            throw new org.testng.SkipException("Symbolic links are not supported: " + e.getMessage());
        }
        setClassPath(classes);

        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR),
                List.of("SKILL.md", "references/alias.md", "references/rules.md"));
        Assert.assertEquals(read(SKILL_DIR, "references/alias.md"), "dir rules");
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "references/secret.md"));
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "assets/secret.md"));
    }

    @Test
    public void testDirectoryEntryDoesNotFollowLinksOutOfTheSkill() throws IOException {
        Path classes = tempDir.resolve("classes");
        write(classes.resolve("resources/p/private.md"), "private");
        Path skill = classes.resolve("resources/p/a/skills/x");
        write(skill.resolve("SKILL.md"), "dir skill");
        write(skill.resolve("references/rules.md"), "dir rules");
        Path other = classes.resolve("resources/p/a/skills/y");
        write(other.resolve("SKILL.md"), "other skill");
        write(other.resolve("references/notes.md"), "other notes");
        try {
            // Both targets are in the class-path entry, but outside skill x.
            Files.createSymbolicLink(skill.resolve("references/leak.md"), classes.resolve("resources/p/private.md"));
            Files.createSymbolicLink(skill.resolve("references/notes.md"), other.resolve("references/notes.md"));
            Files.createSymbolicLink(skill.resolve("references/alias.md"), skill.resolve("references/rules.md"));
        } catch (UnsupportedOperationException | IOException e) {
            throw new org.testng.SkipException("Symbolic links are not supported: " + e.getMessage());
        }
        setClassPath(classes);

        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR),
                List.of("SKILL.md", "references/alias.md", "references/rules.md"));
        Assert.assertEquals(SkillUtils.listFiles(SKILLS_DIR), List.of("x/SKILL.md", "x/references/alias.md",
                "x/references/rules.md", "y/SKILL.md", "y/references/notes.md"));
        Assert.assertEquals(read(SKILL_DIR, "references/alias.md"), "dir rules");
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "references/leak.md"));
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "references/notes.md"));
    }

    @Test
    public void testDirectoryEntryRefusesSkillOutsideResources() throws IOException {
        Path classes = tempDir.resolve("classes");
        // A skill outside the resources directory, but still in the class-path entry.
        Path elsewhere = classes.resolve("elsewhere");
        write(elsewhere.resolve("a/skills/x/SKILL.md"), "outside skill");
        write(elsewhere.resolve("a/skills/x/references/rules.md"), "outside rules");
        Files.createDirectories(classes.resolve("resources"));
        try {
            // resources/p leads to it through a linked parent directory.
            Files.createSymbolicLink(classes.resolve("resources/p"), elsewhere);
        } catch (UnsupportedOperationException | IOException e) {
            throw new org.testng.SkipException("Symbolic links are not supported: " + e.getMessage());
        }
        setClassPath(classes);

        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR), List.of());
        Assert.assertEquals(SkillUtils.listFiles(SKILLS_DIR), List.of());
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "SKILL.md"));
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile(SKILL_DIR, "references/rules.md"));
    }

    @Test
    public void testMissingPathGivesEmptyList() throws IOException {
        Path classes = tempDir.resolve("classes");
        write(classes.resolve("resources/p/a/skills/x/SKILL.md"), "dir skill");
        setClassPath(jar("skill.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "skill")), classes,
                tempDir.resolve("missing.jar"));

        Assert.assertEquals(SkillUtils.listFiles("no/such/dir"), List.of());
        Assert.assertEquals(SkillUtils.listFiles("p/a/skills/x/SKILL.md"), List.of());
        Assert.assertThrows(NoSuchFileException.class, () -> SkillUtils.readFile("no/such/dir", "SKILL.md"));
    }

    @Test
    public void testListingSkipsUnsafeJarEntryNames() throws IOException {
        setClassPath(jar("skill.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "skill",
                "resources/" + SKILL_DIR + "/../../evil.md", "evil",
                "resources/" + SKILL_DIR + "/references\\evil.md", "evil")));

        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR), List.of("SKILL.md"));
    }

    @Test
    public void testListingSkipsUnsafeDirectoryFileNames() throws IOException {
        Path skill = tempDir.resolve("classes/resources/p/a/skills/x");
        write(skill.resolve("SKILL.md"), "dir skill");
        write(skill.resolve("references/rules.md"), "dir rules");
        try {
            write(skill.resolve("references/api:v2.md"), "colon");
            write(skill.resolve("references/a\\b.md"), "backslash");
        } catch (IOException | java.nio.file.InvalidPathException e) {
            throw new org.testng.SkipException("The file system does not allow these names: " + e.getMessage());
        }
        setClassPath(tempDir.resolve("classes"));

        // Every listed name can be read: the reader refuses ':' and backslashes.
        Assert.assertEquals(SkillUtils.listFiles(SKILL_DIR), List.of("SKILL.md", "references/rules.md"));
    }

    @Test(dataProvider = "hostilePaths")
    public void testHostileRelativePathIsRefused(String relativePath) throws IOException {
        Path classes = tempDir.resolve("classes");
        write(classes.resolve("resources/p/a/skills/x/SKILL.md"), "dir skill");
        write(classes.resolve("resources/p/a/secret.md"), "secret");
        setClassPath(classes, jar("skill.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "skill")));

        Assert.assertThrows(IllegalArgumentException.class, () -> SkillUtils.readFile(SKILL_DIR, relativePath));
    }

    @DataProvider
    public Object[][] hostilePaths() {
        return new Object[][]{
                {""}, {"/etc/passwd"}, {"../secret.md"}, {"../../secret.md"}, {"references/../../secret.md"},
                {"references/.."}, {"references/./rules.md"}, {"references//rules.md"},
                {"references\\..\\..\\secret.md"}, {"C:\\Windows\\win.ini"}, {"C:secret.md"}
        };
    }

    @Test(dataProvider = "hostileSkillDirs")
    public void testHostileSkillDirIsRefused(String skillDir) throws IOException {
        setClassPath(jar("skill.jar", Map.of("resources/" + SKILL_DIR + "/SKILL.md", "skill")));

        Assert.assertThrows(IllegalArgumentException.class, () -> SkillUtils.readFile(skillDir, "SKILL.md"));
        Assert.assertThrows(IllegalArgumentException.class, () -> SkillUtils.listFiles(skillDir));
    }

    @DataProvider
    public Object[][] hostileSkillDirs() {
        return new Object[][]{{""}, {"/p/a"}, {"p/../.."}, {"..\\p"}, {"p/a/"}};
    }

    private Path jar(String name, Map<String, String> entries) throws IOException {
        Path jar = tempDir.resolve(name);
        try (OutputStream out = Files.newOutputStream(jar); JarOutputStream jarOut = new JarOutputStream(out)) {
            for (Map.Entry<String, String> entry : new LinkedHashMap<>(entries).entrySet()) {
                jarOut.putNextEntry(new JarEntry(entry.getKey()));
                jarOut.write(entry.getValue().getBytes(StandardCharsets.UTF_8));
                jarOut.closeEntry();
            }
        }
        return jar;
    }

    private static void write(Path file, String content) throws IOException {
        Files.createDirectories(file.getParent());
        Files.writeString(file, content);
    }

    private static void setClassPath(Path... entries) {
        StringBuilder classPath = new StringBuilder();
        for (Path entry : entries) {
            if (!classPath.isEmpty()) {
                classPath.append(File.pathSeparator);
            }
            classPath.append(entry);
        }
        System.setProperty("java.class.path", classPath.toString());
    }

    private static String read(String skillDir, String relativePath) throws IOException {
        return new String(SkillUtils.readFile(skillDir, relativePath), StandardCharsets.UTF_8);
    }
}
