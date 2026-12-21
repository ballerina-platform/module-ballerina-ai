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

import io.ballerina.runtime.api.creators.ValueCreator;
import io.ballerina.runtime.api.utils.StringUtils;
import io.ballerina.runtime.api.values.BString;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.nio.file.FileSystem;
import java.nio.file.FileSystemAlreadyExistsException;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.Map;
import java.util.StringJoiner;
import java.util.TreeSet;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.stream.Stream;

import static io.ballerina.stdlib.ai.ModuleUtils.createError;

/**
 * Native helpers used to load Agent Skills.
 */
public final class SkillUtils {

    private static final String RESOURCES_DIR = "resources";
    private static final String SKILL_FILE_NAME = "SKILL.md";

    private SkillUtils() {
    }

    /**
     * Resolves a path to its real path, following symbolic links.
     * <p>
     * {@code file:normalizePath(path, file:SYMLINK)} from {@code ballerina/file} is not a substitute: it uses
     * {@link java.nio.file.Files#readSymbolicLink}, which only reads the target of the last path element (one link,
     * possibly relative), does not resolve symbolic links in parent directories, and fails if the path is not a link.
     * A skill resource must be checked against the location it really points to, so {@link Path#toRealPath} is used.
     *
     * @param path the path to resolve
     * @return the real path, or an error if the path cannot be resolved
     */
    public static Object getRealPath(BString path) {
        try {
            return StringUtils.fromString(Path.of(path.getValue()).toRealPath().toString());
        } catch (IOException | InvalidPathException | SecurityException e) {
            return createError("Failed to resolve path '" + path.getValue() + "': " + e.getMessage());
        }
    }

    /**
     * Lists the files under a directory of the {@code resources} directory that {@code bal build} packages with the
     * program, recursively.
     * <p>
     * On the JVM, the executable has no entries for directories, so a directory can't be found with
     * {@link ClassLoader#getResource}. The jars and directories on the class path are scanned instead: the executable
     * jar when the program runs with {@code bal run} or {@code java -jar}, or the merged {@code resources.jar} when it
     * runs with {@code bal test}. In a GraalVM native image there is no class path: the resources embedded in the
     * image are walked through the {@code resource:/} file system instead.
     * <p>
     * {@code bal build} merges the {@code resources} directories of the package and all its dependencies into one
     * tree, so a dependency that packages files under the same path adds them to the listing: files to a skill, or
     * skills to a directory of skills. Only a file that both packages hold is resolved to one of them, with a build
     * warning. On the JVM only the first class-path entry, in class-path order, that holds a file under the directory
     * is listed, and files are only read from that entry: see {@link #readPackagedFile}.
     *
     * @param dir the directory, relative to the {@code resources} directory, without leading or trailing slashes
     * @return the file paths relative to {@code dir}, separated by {@code /} and sorted, or an error if the class
     *         path can't be read
     */
    public static Object listPackagedFiles(BString dir) {
        try {
            BString[] values = listFiles(dir.getValue()).stream().map(StringUtils::fromString)
                    .toArray(BString[]::new);
            return ValueCreator.createArrayValue(values);
        } catch (IOException | IllegalArgumentException | SecurityException e) {
            return createError("Failed to list packaged skill files in '" + RESOURCES_DIR + "/" + dir.getValue()
                    + "': " + e.getMessage());
        }
    }

    /**
     * Reads a file of a skill packaged with the program in the {@code resources} directory.
     * <p>
     * On the JVM, the file is read from the first class-path entry, in class-path order, that holds the skill's
     * {@code SKILL.md}, which is the entry {@link #listPackagedFiles} listed the skill from. In a GraalVM native image
     * it is read from the resources embedded in the image. As {@link #listPackagedFiles} explains, the build merges
     * the resources of all packages, so the file may have been packaged by a dependency.
     *
     * @param skillDir     the skill directory, relative to the {@code resources} directory, separated by {@code /}
     * @param relativePath the file path, relative to the skill directory, separated by {@code /}
     * @return the file content, or an error if either path is invalid, or the file doesn't exist or can't be read
     */
    public static Object readPackagedFile(BString skillDir, BString relativePath) {
        String name = RESOURCES_DIR + "/" + skillDir.getValue() + "/" + relativePath.getValue();
        try {
            return ValueCreator.createArrayValue(readFile(skillDir.getValue(), relativePath.getValue()));
        } catch (NoSuchFileException e) {
            return createError("Packaged file '" + name + "' does not exist");
        } catch (IOException | IllegalArgumentException | SecurityException e) {
            return createError("Failed to read packaged file '" + name + "': " + e.getMessage());
        }
    }

    /**
     * Lists the files under a directory of the {@code resources} directory, from the first class-path entry that
     * holds any.
     *
     * @param dir the directory, relative to the {@code resources} directory
     * @return the file paths relative to {@code dir}, sorted, or an empty list if no entry holds a file under it
     * @throws IOException if a class-path entry can't be read
     */
    static List<String> listFiles(String dir) throws IOException {
        List<String> dirSegments = segments(dir, "directory");
        if (inNativeImage()) {
            return listNativeImage(dirSegments);
        }
        for (Path entry : classPathEntries()) {
            List<String> files = isJar(entry) ? listJar(entry, dirSegments) : listDirectory(entry, dirSegments);
            if (!files.isEmpty()) {
                return files;
            }
        }
        return List.of();
    }

    /**
     * Reads a file of a skill directory, from the first class-path entry that holds the skill's {@code SKILL.md}.
     *
     * @param skillDir     the skill directory, relative to the {@code resources} directory
     * @param relativePath the file path, relative to the skill directory
     * @return the file content
     * @throws IllegalArgumentException if either path is absolute, contains {@code ..} or a backslash
     * @throws NoSuchFileException      if no entry holds the skill, or the skill's entry doesn't hold the file
     * @throws IOException              if a class-path entry or the file can't be read
     */
    static byte[] readFile(String skillDir, String relativePath) throws IOException {
        List<String> dirSegments = segments(skillDir, "skill directory");
        List<String> fileSegments = segments(relativePath, "file path");
        List<String> skillMd = new ArrayList<>(dirSegments);
        skillMd.add(SKILL_FILE_NAME);
        List<String> file = new ArrayList<>(dirSegments);
        file.addAll(fileSegments);
        if (inNativeImage()) {
            return readNativeImage(skillMd, file);
        }
        for (Path entry : classPathEntries()) {
            if (isJar(entry)) {
                try (JarFile jarFile = new JarFile(entry.toFile())) {
                    if (jarFileEntry(jarFile, skillMd) == null) {
                        continue;
                    }
                    JarEntry jarEntry = jarFileEntry(jarFile, file);
                    if (jarEntry == null) {
                        throw new NoSuchFileException(entryName(file));
                    }
                    try (InputStream stream = jarFile.getInputStream(jarEntry)) {
                        return stream.readAllBytes();
                    }
                }
            }
            Path root = entry.toRealPath();
            // The skill's own directory bounds what a link in it can name, as for a local skill. It must itself be in
            // the entry's resources directory, even when a linked parent directory leads to it.
            Path skill = realPath(resolve(root, dirSegments));
            Path resources = realPath(root.resolve(RESOURCES_DIR));
            if (skill == null || resources == null || !skill.startsWith(resources)
                    || directoryFile(skill, root, skillMd) == null) {
                continue;
            }
            Path path = directoryFile(skill, root, file);
            if (path == null) {
                throw new NoSuchFileException(entryName(file));
            }
            return Files.readAllBytes(path);
        }
        throw new NoSuchFileException(entryName(skillMd));
    }

    /**
     * Whether the program runs as a GraalVM native image, which has no class path; its resources are embedded in it.
     */
    static boolean inNativeImage() {
        return System.getProperty("org.graalvm.nativeimage.imagecode") != null;
    }

    /**
     * The file system over the resources embedded in a native image. It is shared by the whole image and never
     * closed: another caller may have opened it first.
     */
    private static FileSystem resourceFileSystem() throws IOException {
        URI uri = URI.create("resource:/");
        try {
            return FileSystems.newFileSystem(uri, Map.of());
        } catch (FileSystemAlreadyExistsException e) {
            return FileSystems.getFileSystem(uri);
        }
    }

    private static Path nativeImagePath(FileSystem fileSystem, List<String> segments) {
        return fileSystem.getPath("/" + entryName(segments));
    }

    /**
     * Lists the files under a directory of the resources embedded in a native image.
     *
     * @return the file paths relative to the directory, sorted, or an empty list if the image has no such directory
     */
    private static List<String> listNativeImage(List<String> dirSegments) throws IOException {
        Path dir = nativeImagePath(resourceFileSystem(), dirSegments);
        if (!Files.isDirectory(dir)) {
            return List.of();
        }
        TreeSet<String> files = new TreeSet<>();
        try (Stream<Path> paths = Files.walk(dir)) {
            paths.filter(Files::isRegularFile).forEach(path -> {
                StringJoiner name = new StringJoiner("/");
                dir.relativize(path).forEach(segment -> name.add(segment.toString()));
                if (isSafeName(name.toString())) {
                    files.add(name.toString());
                }
            });
        }
        return new ArrayList<>(files);
    }

    /**
     * Reads a skill file from the resources embedded in a native image.
     *
     * @throws NoSuchFileException if the image has no such skill, or the skill has no such regular file
     */
    private static byte[] readNativeImage(List<String> skillMd, List<String> file) throws IOException {
        FileSystem fileSystem = resourceFileSystem();
        if (!Files.isRegularFile(nativeImagePath(fileSystem, skillMd))) {
            throw new NoSuchFileException(entryName(skillMd));
        }
        if (!Files.isRegularFile(nativeImagePath(fileSystem, file))) {
            throw new NoSuchFileException(entryName(file));
        }
        try (InputStream stream = SkillUtils.class.getClassLoader().getResourceAsStream(entryName(file))) {
            if (stream == null) {
                throw new NoSuchFileException(entryName(file));
            }
            return stream.readAllBytes();
        }
    }

    /**
     * Splits a relative path into its segments, refusing a path that could name a file outside the directory it is
     * relative to.
     */
    private static List<String> segments(String path, String kind) {
        if (path.isEmpty() || path.startsWith("/") || path.contains("\\") || path.contains(":")) {
            throw new IllegalArgumentException("invalid " + kind + " '" + path + "': use a relative path separated "
                    + "by '/'");
        }
        List<String> segments = List.of(path.split("/", -1));
        for (String segment : segments) {
            if (segment.isEmpty() || segment.equals(".") || segment.equals("..")) {
                throw new IllegalArgumentException("invalid " + kind + " '" + path + "': empty, '.' and '..' "
                        + "segments are not allowed");
            }
        }
        return segments;
    }

    /**
     * Returns the entries of the class path that exist, as jars or directories, in class-path order.
     */
    private static List<Path> classPathEntries() {
        List<Path> entries = new ArrayList<>();
        for (String entry : System.getProperty("java.class.path", "").split(File.pathSeparator)) {
            if (entry.isEmpty()) {
                continue;
            }
            Path path = Path.of(entry);
            if (Files.isDirectory(path) || isJar(path)) {
                entries.add(path);
            }
        }
        return entries;
    }

    private static boolean isJar(Path path) {
        return Files.isRegularFile(path) && path.toString().endsWith(".jar");
    }

    private static String entryName(List<String> segments) {
        return RESOURCES_DIR + "/" + String.join("/", segments);
    }

    private static JarEntry jarFileEntry(JarFile jarFile, List<String> segments) {
        JarEntry entry = jarFile.getJarEntry(entryName(segments));
        return entry == null || entry.isDirectory() ? null : entry;
    }

    private static List<String> listJar(Path jar, List<String> dirSegments) throws IOException {
        String prefix = entryName(dirSegments) + "/";
        TreeSet<String> files = new TreeSet<>();
        try (JarFile jarFile = new JarFile(jar.toFile())) {
            Enumeration<JarEntry> entries = jarFile.entries();
            while (entries.hasMoreElements()) {
                JarEntry entry = entries.nextElement();
                String name = entry.getName();
                if (!entry.isDirectory() && name.startsWith(prefix) && isSafeName(name.substring(prefix.length()))) {
                    files.add(name.substring(prefix.length()));
                }
            }
        }
        return new ArrayList<>(files);
    }

    private static boolean isSafeName(String name) {
        try {
            segments(name, "file path");
            return true;
        } catch (IllegalArgumentException e) {
            return false;
        }
    }

    /**
     * Lists the files under a directory of a directory class-path entry. Symbolic links are not followed out of the
     * skill they are in: a linked directory is not walked, and a linked file is listed only if its real path is under
     * the skill's directory, which {@link #readFile} reads it from.
     */
    private static List<String> listDirectory(Path entry, List<String> dirSegments) throws IOException {
        Path root = entry.toRealPath();
        Path dir = resolve(root, dirSegments);
        Path resources = realPath(root.resolve(RESOURCES_DIR));
        if (!Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS) || resources == null
                || !dir.toRealPath().startsWith(resources)) {
            // A linked directory is not listed, even if it stays under the entry: Files.walk wouldn't descend it. A
            // directory a linked parent leads out of the resources directory is not listed either.
            return List.of();
        }
        Path realDir = dir.toRealPath();
        boolean singleSkill = Files.exists(dir.resolve(SKILL_FILE_NAME), LinkOption.NOFOLLOW_LINKS);
        TreeSet<String> files = new TreeSet<>();
        try (Stream<Path> paths = Files.walk(dir)) {
            paths.filter(path -> {
                Path boundary = singleSkill ? realDir : skillOf(dir, realDir, path);
                return boundary != null && isFileUnder(boundary, path);
            }).forEach(path -> {
                Path relative = dir.relativize(path);
                StringJoiner name = new StringJoiner("/");
                relative.forEach(segment -> name.add(segment.toString()));
                // A name the reader refuses, such as one with ':' or a backslash, is not listed, as in a jar.
                if (isSafeName(name.toString())) {
                    files.add(name.toString());
                }
            });
        }
        return new ArrayList<>(files);
    }

    /**
     * In a directory of skills, the real path of the skill directory a file is in: the immediate sub-directory that
     * holds it. A file directly in the directory of skills, which belongs to no skill, is bounded by that directory.
     */
    private static Path skillOf(Path dir, Path realDir, Path path) {
        Path relative = dir.relativize(path);
        if (relative.getNameCount() == 0 || relative.toString().isEmpty()) {
            return realDir;
        }
        Path first = dir.resolve(relative.getName(0));
        return Files.isDirectory(first, LinkOption.NOFOLLOW_LINKS) ? realPath(first) : realDir;
    }

    /**
     * Returns the real path of the file a path names in a directory class-path entry, or {@code null} if there is no
     * such regular file, or its real path is not under {@code boundary}: the real path of the skill's directory.
     */
    private static Path directoryFile(Path boundary, Path root, List<String> segments) {
        Path path = resolve(root, segments);
        return isFileUnder(boundary, path) ? realPath(path) : null;
    }

    private static Path realPath(Path path) {
        try {
            return path.toRealPath();
        } catch (IOException | SecurityException e) {
            return null;
        }
    }

    /**
     * Returns whether a path names a regular file whose real path, with every symbolic link resolved, is under
     * {@code boundary}, a real path.
     */
    private static boolean isFileUnder(Path boundary, Path path) {
        Path real = realPath(path);
        return real != null && real.startsWith(boundary) && Files.isRegularFile(real);
    }

    private static Path resolve(Path root, List<String> segments) {
        Path path = root.resolve(RESOURCES_DIR);
        for (String segment : segments) {
            path = path.resolve(segment);
        }
        return path;
    }
}
