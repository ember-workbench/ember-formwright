// Shared settings of each module: Java 21, the Spring Boot dependency versions, and JUnit 5.
plugins {
    id("com.vanniktech.maven.publish") apply false
}

val springBootVersion = providers.gradleProperty("springBootVersion").get()
// The two libraries that go to Maven Central. The conformance app does not.
val published = setOf("formwright-idempotency-core", "formwright-idempotency-spring-boot-starter")
val vectors = layout.projectDirectory.dir("../protocol/vectors").asFile.canonicalPath

// The build output goes to dist/, not build/: the repository ignores each dist/ folder (git,
// Prettier and ESLint), so `pnpm format:check` does not read the test reports.
allprojects {
    layout.buildDirectory.set(layout.projectDirectory.dir("dist"))
}

subprojects {
    apply(plugin = "java-library")

    group = "com.joegaudet.formwright"
    version = "0.1.0"

    extensions.configure<JavaPluginExtension> {
        withSourcesJar()
    }

    tasks.withType<JavaCompile>().configureEach {
        options.release.set(21)
        options.encoding = "UTF-8"
        // Each lint warning fails the build. "processing" only says that the configuration
        // processor reads @ConfigurationProperties and leaves the other annotations to Spring.
        options.compilerArgs.addAll(listOf("-parameters", "-Xlint:all,-processing", "-Werror"))
    }

    // A library takes the BOM only to compile and to test, so its published files do not bring the
    // Spring Boot version of the build to an app (checkPublication). The app also takes it at runtime.
    val bom = dependencies.platform("org.springframework.boot:spring-boot-dependencies:$springBootVersion")
    val bomScopes = listOf("compileOnly", "annotationProcessor", "testImplementation")
    (if (name in published) bomScopes else bomScopes + "implementation").forEach {
        dependencies.add(it, bom)
    }
    dependencies {
        "testImplementation"("org.junit.jupiter:junit-jupiter")
        "testImplementation"("org.assertj:assertj-core")
        "testRuntimeOnly"("org.junit.platform:junit-platform-launcher")
    }

    tasks.withType<Test>().configureEach {
        useJUnitPlatform()
        systemProperty("formwright.vectors", vectors)
        testLogging {
            events("failed")
            exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
        }
    }
}

configure(subprojects.filter { it.name in published }) {
    val library = this
    apply(plugin = "com.vanniktech.maven.publish")

    extensions.configure<com.vanniktech.maven.publish.MavenPublishBaseExtension> {
        // release-servers.yml runs publishAndReleaseToMavenCentral with the secrets of the repository.
        publishToMavenCentral()
        signAllPublications()
        coordinates(library.group.toString(), library.name, library.version.toString())
        pom {
            name.set(library.name)
            description.set(library.provider { library.description })
            url.set("https://ember-workbench.dev/formwright/")
            inceptionYear.set("2026")
            licenses {
                license {
                    name.set("MIT")
                    url.set("https://opensource.org/license/mit")
                    distribution.set("repo")
                }
            }
            developers {
                developer {
                    id.set("joegaudet")
                    name.set("Joe Gaudet")
                    url.set("https://github.com/joegaudet")
                }
            }
            scm {
                url.set("https://github.com/ember-workbench/ember-formwright")
                connection.set("scm:git:https://github.com/ember-workbench/ember-formwright.git")
                developerConnection.set("scm:git:ssh://git@github.com/ember-workbench/ember-formwright.git")
            }
        }
    }

    // The test fixtures hold the store suite. They bring JUnit, AssertJ and the BOM, so they stay
    // out of Maven Central.
    afterEvaluate {
        val java = components["java"] as AdhocComponentWithVariants
        listOf("testFixturesApiElements", "testFixturesRuntimeElements", "testFixturesSourcesElements").forEach {
            configurations.findByName(it)?.let { variant -> java.withVariantsFromConfiguration(variant) { skip() } }
        }
    }

    // The files that go to Maven Central must give each version, and must not bring the Spring Boot
    // BOM of the build: an app on another Spring Boot version uses the library too. `check` runs
    // this task, so CI runs it on each lane.
    val publication = layout.buildDirectory.dir("publications/maven")
    val checkPublication = tasks.register("checkPublication") {
        group = "verification"
        description = "Checks the POM and the Gradle module file that go to Maven Central."
        dependsOn("generatePomFileForMavenPublication", "generateMetadataFileForMavenPublication")
        val pomFile = publication.map { it.file("pom-default.xml").asFile }
        val moduleFile = publication.map { it.file("module.json").asFile }
        inputs.files(pomFile, moduleFile)
        doLast {
            val problems = mutableListOf<String>()
            val pom = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder()
                .parse(pomFile.get()).documentElement
            fun text(path: String) = path.split("/").fold(listOf(pom)) { nodes, tag ->
                nodes.flatMap { node ->
                    val children = node.childNodes
                    (0 until children.length).map { children.item(it) }
                        .filterIsInstance<org.w3c.dom.Element>().filter { it.tagName == tag }
                }
            }.map { it.textContent.trim() }
            listOf("name", "description", "url", "licenses/license/name", "developers/developer/name", "scm/url")
                .filter { text(it).none(String::isNotEmpty) }
                .forEach { problems += "The POM has no $it." }
            if (text("dependencyManagement").isNotEmpty()) problems += "The POM has a dependencyManagement section."
            val dependencies = pom.getElementsByTagName("dependency")
            for (i in 0 until dependencies.length) {
                val dependency = dependencies.item(i) as org.w3c.dom.Element
                val id = listOf("groupId", "artifactId").joinToString(":") {
                    dependency.getElementsByTagName(it).item(0)?.textContent.orEmpty()
                }
                if (dependency.getElementsByTagName("version").length == 0) problems += "The POM gives no version of $id."
            }
            if ("spring-boot-dependencies" in moduleFile.get().readText()) {
                problems += "The Gradle module file brings the Spring Boot BOM."
            }
            if (problems.isNotEmpty()) throw GradleException(problems.joinToString("\n"))
        }
    }
    tasks.named("check") { dependsOn(checkPublication) }
}
