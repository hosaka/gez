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

/** The ABIs libgez.so is built for, and zig's targets for them at minSdk's API level */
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
}

/** Builds libgez.so with zig, into [outputDir]/<ABI> for each of [targets] */
@UntrackedTask(because = "zig build has a cache of its own, which knows what's changed")
abstract class ZigBuild : DefaultTask() {
    @get:Input
    abstract val targets: MapProperty<String, String>

    @get:Input
    abstract val optimize: Property<String>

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
                    "-Doptimize=${optimize.get()}",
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
            // as gez's own releases are
            optimize = if (variant.buildType == "release") "ReleaseSafe" else "Debug"
            ndk = androidComponents.sdkComponents.ndkDirectory.map { it.asFile.absolutePath }
            repository = gezRepository
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(zigBuild, ZigBuild::outputDir)
        variant.sources.res?.addStaticSourceDirectory(gezRepository.dir("assets/android/res").asFile.path)
    }
}
