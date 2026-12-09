package de.youspeed.android.alpha

import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.UUID

/** Install exact release asset bytes through the app downloader in an isolated cache. */
class StagedBundleDownloadInstrumentedTest {
    @Test
    fun downloadStagedGenerationsOverHttps() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext
        val fixture = File(app.filesDir, "staged-bundle-downloads.json")
        assumeTrue("No staged release manifests supplied", fixture.isFile)
        val manifests = JSONArray(fixture.readText())
        assertTrue(manifests.length() > 0)

        val root = File(app.cacheDir, "staged-bundle-test-${UUID.randomUUID()}")
        val fetcher = HttpUrlFetcher()
        try {
            for (index in 0 until manifests.length()) {
                val manifest = manifests.getJSONObject(index)
                val region = manifest.getString("region")
                val version = manifest.getString("bundle_version")
                val endpoint = "https://staged-manifests.invalid/$index/manifest.json"
                val packedBase = manifest.optJSONObject("packed_base")
                // Download short-lived draft assets on the phone before the large context transfer.
                val prefetched = listOfNotNull(
                    manifest.optJSONObject("penalty_rules"),
                    packedBase?.optJSONObject("roads"),
                    packedBase?.optJSONObject("nodes"),
                ).filter { it.optLong("bytes") in 1..(16 * 1024 * 1024) }.mapIndexed { item, artifact ->
                    val url = "https://staged-manifests.invalid/$index/asset-$item"
                    val data = fetcher.fetch(artifact.getString("url"))
                    assertEquals(region, artifact.getLong("bytes"), data.size.toLong())
                    artifact.put("url", url)
                    url to data
                }.toMap()
                val transport = object : HttpFetcher by fetcher {
                    override fun fetch(url: String): ByteArray =
                        if (url == endpoint) manifest.toString().encodeToByteArray() else fetcher.fetch(url)

                    override fun fetchToFile(url: String, destination: File, onProgress: ((Long, Long?) -> Unit)?) {
                        val data = prefetched[url]
                        if (data != null) {
                            destination.writeBytes(data)
                            onProgress?.invoke(data.size.toLong(), data.size.toLong())
                        } else {
                            fetcher.fetchToFile(url, destination, onProgress)
                        }
                    }
                }
                val downloader = BundleBootstrapper(root, transport)
                val result = downloader.syncFromManifestUrl(endpoint) { progress ->
                    if (progress.stage == BundleSyncStage.VALIDATING || progress.stage == BundleSyncStage.COMPLETED) {
                        println("STAGED_BUNDLE_STAGE $region ${progress.stage.name} ${android.os.SystemClock.elapsedRealtime()}")
                    }
                }
                assertEquals(region, BundleSyncMode.FULL_DOWNLOAD, result.mode)
                assertEquals(region, version, result.bundleVersion)
                assertEquals(region, region, downloader.activeState()?.region)
                assertTrue(region, File(result.dbPath).isFile)
                assertEquals(region, 1, downloader.removeDownloadedBundles(region))
                println("STAGED_BUNDLE_DOWNLOADED $region $version")
            }
        } finally {
            root.deleteRecursively()
        }
    }
}
