package lab.speedfixture

import java.util.zip.ZipFile

fun main(args: Array<String>) {
    ZipFile(args.single()).use { archive ->
        println(Replay.checkAll { archive.getInputStream(archive.getEntry("assets/$it")) })
    }
}
