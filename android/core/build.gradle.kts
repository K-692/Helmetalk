// Platform-independent Helmetalk logic: wire format, Wi-Fi/hotspot link and ride session.
// Plain Kotlin/JVM, so it is unit-tested on any computer and talks to the iPhone app in tests.
plugins {
    id("org.jetbrains.kotlin.jvm")
}

kotlin { jvmToolchain(17) }

dependencies {
    testImplementation("junit:junit:4.13.2")
}

tasks.test {
    // Cross-platform test against the iPhone app in the Simulator (off by default).
    if (project.hasProperty("ht.ios")) systemProperty("ht.ios", "1")
    project.findProperty("ht.song")?.let { systemProperty("ht.song", it.toString()) }
    testLogging { showStandardStreams = project.hasProperty("ht.ios") }
}
