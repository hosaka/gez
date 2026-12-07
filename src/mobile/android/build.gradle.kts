import java.util.Properties
import javax.inject.Inject

plugins {
    alias(libs.plugins.androidApplication)
}

val gezRepository: Directory = layout.projectDirectory.dir("../../..")

data class AppVersion(val name: String, val code: Int)

val appVersion: AppVersion = providers.fileContents(gezRepository.file("build.zig.zon")).asText.map { zon ->
    val (major, minor, patch) = Regex("""^    \.version = "(\d+)\.(\d+)\.(\d+)",$""", RegexOption.MULTILINE)
        .find(zon)?.destructured?.toList()?.map(String::toInt)
        ?: throw GradleException("build.zig.zon has no major.minor.patch .version")
    if (minor > 99 || patch > 99) {
        throw GradleException("gez $major.$minor.$patch has a minor or patch over 99, which the versionCode has no room for")
    }
    AppVersion("$major.$minor.$patch", major * 10000 + minor * 100 + patch)
}.get()

/** Gitignored, with the storeFile, storePassword and keyAlias that Android Studio writes */
val keystoreProperties: Properties? = providers.fileContents(layout.projectDirectory.file("keystore.properties"))
    .asText.map { text -> Properties().apply { load(text.reader()) } }.orNull

/** From keystore.properties, or else the environment. Without it a release build has the debug key, to try it out with. */
val releaseKey: Map<String, String?> = mapOf(
    "storeFile" to "GEZ_KEYSTORE_FILE",
    "storePassword" to "GEZ_KEYSTORE_PASSWORD",
    "keyAlias" to "GEZ_KEY_ALIAS",
).let { variables ->
    val key = variables.mapValues { (property, variable) ->
        (keystoreProperties?.getProperty(property) ?: providers.environmentVariable(variable).orNull)?.takeIf(String::isNotBlank)
    }
    // half of it means a release, which mustn't go out with a key it can't be updated from
    if (key.values.any { it == null } && key.values.any { it != null }) {
        val missing = key.filterValues { it == null }.keys.joinToString { "$it/${variables.getValue(it)}" }
        throw GradleException("The release key has no $missing: set all of it, or none for the debug key")
    }
    key
}
val releaseSigned = releaseKey.values.all { it != null }

val zigTargets = mapOf(
    "arm64-v8a" to "aarch64-linux-android",
    "x86_64" to "x86_64-linux-android",
).mapValues { (_, target) -> "$target.${libs.versions.android.minSdk.get()}" }

android {
    namespace = "cc.hosaka.gez"
    compileSdk = libs.versions.android.compileSdk.get().toInt()
    buildToolsVersion = libs.versions.android.buildTools.get()
    ndkVersion = libs.versions.android.ndk.get()

    defaultConfig {
        applicationId = "cc.hosaka.gez"
        minSdk = libs.versions.android.minSdk.get().toInt()
        targetSdk = libs.versions.android.targetSdk.get().toInt()
        versionCode = appVersion.code
        versionName = appVersion.name
    }

    signingConfigs {
        if (releaseSigned) {
            create("release") {
                storeFile = file(releaseKey.getValue("storeFile")!!)
                storePassword = releaseKey.getValue("storePassword")
                keyAlias = releaseKey.getValue("keyAlias")
                // a PKCS12 keystore has the one password, for its keys as well
                keyPassword = releaseKey.getValue("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (releaseSigned) "release" else "debug")
        }
    }
}

/** gez's license, and those of what's built into it that ask to go with it */
abstract class Licenses : DefaultTask() {
    @get:InputFile
    abstract val license: RegularFileProperty

    @get:InputFiles
    abstract val licenses: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @get:Inject
    abstract val fs: FileSystemOperations

    @TaskAction
    fun copy() {
        fs.sync {
            from(license)
            from(licenses) { into("licenses") }
            into(outputDir)
        }
    }
}

val licenses = tasks.register<Licenses>("licenses") {
    license = gezRepository.file("LICENSE")
    licenses.from(
        listOf("kotlin", "qoi", "raylib-zig", "roboto-mono", "sameboy", "zaudio", "zclay", "zig")
            .map { gezRepository.file("licenses/$it.txt") },
    )
    outputDir = layout.buildDirectory.dir("generated/licenses")
}

/** Builds libgez.so with zig, into [outputDir]/<ABI> for each of [targets] */
@UntrackedTask(because = "zig build has a cache of its own, which knows what's changed")
abstract class ZigBuild : DefaultTask() {
    @get:Input
    abstract val targets: MapProperty<String, String>

    @get:Input
    abstract val ndk: Property<String>

    @get:Internal
    abstract val repository: DirectoryProperty

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @get:Inject
    abstract val exec: ExecOperations

    @TaskAction
    fun build() {
        for ((abi, target) in targets.get()) {
            exec.exec {
                workingDir = repository.get().asFile
                commandLine(
                    "zig", "build",
                    "-Dtarget=$target",
                    // a Debug build can't run the Game Boy at full speed on a phone
                    "-Doptimize=ReleaseSafe",
                    "-Dandroid-ndk=${ndk.get()}",
                    "--prefix-lib-dir", outputDir.get().dir(abi).asFile.absolutePath,
                )
            }
        }
    }
}

androidComponents {
    onVariants { variant ->
        val zigBuild = tasks.register<ZigBuild>("zigBuild${variant.name.replaceFirstChar(Char::uppercase)}") {
            targets = zigTargets
            ndk = androidComponents.sdkComponents.ndkDirectory.map { it.asFile.absolutePath }
            repository = gezRepository
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(zigBuild, ZigBuild::outputDir)
        variant.sources.res?.addStaticSourceDirectory(gezRepository.dir("assets/android/res").asFile.path)
        variant.sources.assets?.addGeneratedSourceDirectory(licenses, Licenses::outputDir)
    }
}
