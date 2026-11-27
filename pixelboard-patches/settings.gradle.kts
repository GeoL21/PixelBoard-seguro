rootProject.name = "pixelboard-patches"

pluginManagement {
    repositories {
        // fork-seguro: el plugin de Morphe y sus dependencias (morphe-patcher, smali, ARSCLib)
        // se compilan desde el codigo fuente y se publican en mavenLocal. Sin jitpack ni GitHub Packages.
        mavenLocal()
        gradlePluginPortal()
        google()
    }
}

plugins {
    id("app.morphe.patches") version "1.3.3"
}
