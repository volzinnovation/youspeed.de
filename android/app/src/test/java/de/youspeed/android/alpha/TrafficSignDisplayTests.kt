package de.youspeed.android.alpha

import java.io.File
import java.time.Instant
import org.junit.Assert.*
import org.junit.Test

class TrafficSignDisplayTests {
    @Test fun mobiDataContoursFollowGermanPictogramsInBothLayouts() {
        val shared = listOf(File("../../shared"), File("../shared"), File("shared")).first(File::isDirectory)
        val sign = requireNotNull(catalog.pictogram("give_way"))
        val path = requireNotNull(sign.mobiDataContourPath())
        assertEquals("tsr/sign-pictograms/national/DE/contours/de-205.png", path)
        val legacy = sign.copy(imagePath = "tsr/sign-pictograms/png/de-205.png")
        val oldPath = requireNotNull(legacy.mobiDataContourPath())
        assertEquals("tsr/sign-pictograms/contours/de-205.png", oldPath)
        assertArrayEquals(File(shared, path).readBytes(), File(shared, oldPath).readBytes())
        assertNull(sign.copy(imagePath = "tsr/sign-pictograms/national/FR/png/de-205.png").mobiDataContourPath())
        assertNull(sign.copy(imagePath = "tsr/sign-pictograms/national/DE/png/../de-205.png").mobiDataContourPath())
        assertNull(sign.copy(imagePath = null).mobiDataContourPath())
    }

    @Test fun briefSecondarySignWindowDoesNotRestartOnRepeatedOrAlternatingFrames() {
        val window = SecondarySignDisplayWindow()
        assertEquals(3_000L, window.observe("stop", 0))
        assertEquals(4_000L, window.observe("give_way", 1_000))
        assertEquals(3_000L, window.observe("stop", 2_000))
        assertEquals(3_000L, window.observe("stop", 3_100))
        assertEquals(9_100L, window.observe("stop", 6_100))
        val policy = SecondarySignDisplayPolicy
        for (identifier in listOf("bus:stop", "DE:315-50", "give_way", "stop", "priority:start", "no_parking")) {
            assertEquals(identifier, SecondarySignDisplayPolicy.Presentation.BRIEF, policy.presentation(identifier))
        }
        for (identifier in listOf("DE:136-10", "DE:301")) {
            assertEquals(identifier, SecondarySignDisplayPolicy.Presentation.PERSISTENT, policy.presentation(identifier))
        }
        for (identifier in listOf("arrow_through", "DE:222-10", "DE:310", "DE:311", "DE:278-70", "DE:274.2")) {
            assertEquals(identifier, SecondarySignDisplayPolicy.Presentation.HIDDEN, policy.presentation(identifier))
        }
        assertEquals(SecondarySignDisplayPolicy.Presentation.PERSISTENT, policy.presentation("AB25", country = "FR"))
        assertEquals(SecondarySignDisplayPolicy.Presentation.BRIEF, policy.presentation("AB3a", country = "FR"))
        assertEquals(SecondarySignDisplayPolicy.Presentation.BRIEF, policy.presentation("C3", country = "FR"))
        assertEquals(SecondarySignDisplayPolicy.Presentation.PERSISTENT, policy.presentation("B03", country = "NL"))
    }

    @Test fun allFiveCountryManifestsUseActualVocabularyAndReviewedActions() {
        val root = listOf(File("../.."), File(".."), File(".")).first { File(it, "shared/tsr").isDirectory }
        val expected = mapOf(
            "FR" to mapOf("B31" to TrafficSignActionKind.ALL_RESTRICTIONS_END, "B33-70" to TrafficSignActionKind.MAXIMUM_SPEED_END,
                "EB10" to TrafficSignActionKind.CITY_ENTRY, "EB20" to TrafficSignActionKind.CITY_EXIT,
                "C208" to TrafficSignActionKind.MOTORWAY_EXIT, "C108" to TrafficSignActionKind.MOTORROAD_EXIT,
                "B54" to TrafficSignActionKind.PEDESTRIAN_ZONE_START, "B55" to TrafficSignActionKind.PEDESTRIAN_ZONE_END),
            "BE" to mapOf("city:start" to TrafficSignActionKind.CITY_ENTRY, "city:end" to TrafficSignActionKind.CITY_EXIT),
            "CH" to mapOf("zone:calm" to TrafficSignActionKind.ZONE_START, "zone:calm:end" to TrafficSignActionKind.ZONE_END,
                "zone:pedestrian" to TrafficSignActionKind.PEDESTRIAN_ZONE_START, "zone:pedestrian:end" to TrafficSignActionKind.PEDESTRIAN_ZONE_END),
        )
        for (country in listOf("DE", "BE", "FR", "NL", "CH")) {
            val pack = TrafficSignModelPackJson.decode(File(root, "android/app/src/main/assets/tsr/$country.panoramax-bootstrap.tsrmodelpack/manifest.json").readText())
            val model = File(root, "shared/tsr/prolix-${country.lowercase()}-class-catalog-v1.json").readText()
            val mapping = File(root, "shared/tsr/sign-mappings/$country.json").readText()
            val baseline = TrafficSignDisplayCatalog.decode(
                TrafficSignDisplayCatalog.coreProjection(model, mapping, documentation = false), country,
            )
            val classifier = requireNotNull(pack.classifier)
            val actualLabels = pack.classMapping.map { it.classId }
            val national = if (classifier.componentId == TrafficSignClassifierGeometry.S1_COMPONENT_ID) {
                baseline.withClassifier(classifier.sourceCheckpoint.sha256, actualLabels)
            } else baseline
            assertEquals(actualLabels, national.classLabels)
            for (mapping in pack.classMapping) {
                val action = candidate(mapping.classId, mapping.semantic).toAction(country)
                expected[country]?.get(mapping.classId)?.let { assertEquals("$country:${mapping.classId}", it, action.kind) }
                if (mapping.semantic.kind == TrafficSignSemanticKind.UNKNOWN) {
                    assertTrue("$country:${mapping.classId}", action.kind in setOf(TrafficSignActionKind.UNKNOWN, TrafficSignActionKind.NON_SPEED_RESTRICTION_END))
                }
                if (mapping.semantic.kind == TrafficSignSemanticKind.ZONE_END) assertEquals(mapping.semantic.value, action.valueKmh)
            }
            val endClass = if (country == "FR") "B31" else "no:end"
            assertNotNull(country, baseline.pictogram(endClass))
            assertEquals(country, endClass in actualLabels, national.pictogram(endClass) != null)
            assertNull(national.pictogram("maxheight"))
            assertNull(national.pictogram("maxspeed:end"))
        }
    }

    @Test fun bundledCoreMappingPreservesLiveMetadataAndProvidesBothGradeReferences() {
        val root = listOf(File("../../shared/tsr"), File("../shared/tsr"), File("shared/tsr")).first(File::isDirectory)
        for (country in listOf("BE", "CH", "DE", "FR", "NL")) {
            val model = File(root, "prolix-${country.lowercase()}-class-catalog-v1.json").readText()
            val mapping = File(root, "sign-mappings/$country.json").readText()
            val previous = TrafficSignDisplayCatalog.decode(model, country)
            val projected = TrafficSignDisplayCatalog.decode(
                TrafficSignDisplayCatalog.coreProjection(model, mapping, documentation = false), country,
            )
            assertEquals(previous.checkpointSha256, projected.checkpointSha256)
            assertEquals(previous.classLabels, projected.classLabels)
            for (id in previous.classLabels) {
                assertEquals("$country:$id", previous.pictogram(id), projected.pictogram(id))
            }
            if (country == "DE") {
                val docs = TrafficSignDisplayCatalog.coreProjection(model, mapping, documentation = true)
                assertTrue(docs.contains("national/DE/png/de-108-12.png"))
                assertTrue(docs.contains("national/DE/png/de-110-12.png"))
                assertNull(projected.pictogram("hazard:incline"))
                assertNull(projected.pictogram("maxspeed:25"))
            }
        }
    }

    private val catalog = listOf(File("../../shared"), File("../shared"), File("shared"))
        .map { File(it, TrafficSignDisplayCatalog.ASSET_PATH) }.first(File::isFile)
        .readText().let(TrafficSignDisplayCatalog::decode)

    @Test fun latestOtherSignReplacesPreviousWhileEmptyAndNumericFramesRetain() {
        val yield = observe("give_way")
        val stop = observe("stop")
        val first = TrafficSignDisplayPolicy.next(null, yield, catalog)
        assertEquals("give_way", first?.classId)
        assertEquals(first, TrafficSignDisplayPolicy.next(first, null, catalog))
        val second = TrafficSignDisplayPolicy.next(first, stop, catalog)
        assertEquals("stop", second?.classId)
        assertEquals(second, TrafficSignDisplayPolicy.next(second, observe("other"), catalog))
        assertEquals(second, TrafficSignDisplayPolicy.next(second, observe("arrow_through"), catalog))
        assertEquals(second,TrafficSignDisplayPolicy.next(second, observe("maxspeed:30", TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 30)), catalog))
        assertEquals(second,TrafficSignDisplayPolicy.next(second, observe("no:end"), catalog))
        assertEquals(second,TrafficSignDisplayPolicy.next(second, observe("motorway:end"), catalog))
        assertNull(catalog.pictogram("DE:310")) // Reference artwork cannot invent a classifier class.
        val pedestrianCrossing = requireNotNull(catalog.pictogram("pedestrian_crossing"))
        assertEquals("pedestrian_crossing", pedestrianCrossing.classId)
        assertEquals("tsr/sign-pictograms/national/DE/png/de-350.png", pedestrianCrossing.imagePath)
        assertEquals("pedestrian_crossing", TrafficSignDisplayPolicy.next(second, observe("pedestrian_crossing"), catalog)?.classId)
        val school = requireNotNull(catalog.pictogram("hazard:school"))
        assertEquals("Kinder", school.labels["de"])
        assertEquals("tsr/sign-pictograms/national/DE/png/de-136-10.png", school.imagePath)
        assertEquals("hazard:school", TrafficSignDisplayPolicy.next(second, observe("hazard:school"), catalog)?.classId)
        val bicycle = requireNotNull(catalog.pictogram("hazard:bicycle"))
        assertEquals("tsr/sign-pictograms/national/DE/png/de-138-10.png", bicycle.imagePath)
        val wildAnimals = requireNotNull(catalog.pictogram("hazard:wild_animals"))
        assertEquals("tsr/sign-pictograms/national/DE/png/de-142-10.png", wildAnimals.imagePath)
        val wind = requireNotNull(catalog.pictogram("hazard:wind"))
        assertEquals("tsr/sign-pictograms/national/DE/png/de-117-10.png", wind.imagePath)
        for (classId in listOf("hazard:bicycle", "hazard:wild_animals", "hazard:wind")) {
            assertNotNull(catalog.pictogram(classId))
            assertEquals(classId, TrafficSignDisplayPolicy.next(second, observe(classId), catalog)?.classId)
        }
        assertTrue(observe("maxspeed:end").isSpeedLimitEnd)
        assertTrue(observe("zone:end").isSpeedLimitEnd)
        assertTrue(observe("zone:30:end").isSpeedLimitEnd)
    }

    @Test fun independentDisplaySelectsClassifierConfidenceWithExistingDetectorAdmissionFloor() {
        val speed = candidate("maxspeed:30", TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 30))
        val stop = candidate("stop").copy(rawScore = 0.30, proposalRawScore = 0.30, classifierRawScore = 0.99)
        val detections = listOf(TrafficSignDetection(speed), TrafficSignDetection(stop))
        assertEquals("maxspeed:30", primaryDetection(detections)?.candidate?.rawClassId)
        assertEquals("stop", TrafficSignDisplayPolicy.accepted(detections)?.rawClassId)
        assertNull(TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(stop.copy(classifierRawScore = 0.899)))))
        assertNull(TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(stop.copy(rawScore = 0.249, proposalRawScore = 0.249)))))
        assertNull(TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(candidate("bad:back")))))
        assertNull(TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(stop.copy(classifierRawScore = 2.0)))))
        assertNull(TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(stop.copy(rawScore = 2.0)))))
        assertThrows(IllegalArgumentException::class.java) { NormalizedTrafficSignBoundingBox(0.9, 0.2, 0.5, 0.2) }
    }

    @Test fun presentationPrefersValidSecondaryAndRetainsNumericAndEndFallbacks() {
        val numeric = candidate("maxspeed:60", TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED, 60, "km/h"))
            .copy(rawScore = .99, classifierRawScore = .99)
        val school = candidate("hazard:school").copy(rawScore = .94, classifierRawScore = .94)
        val detections = listOf(TrafficSignDetection(numeric), TrafficSignDetection(school))
        assertEquals(numeric, TrafficSignDisplayPolicy.accepted(detections))
        val chosen = TrafficSignDisplayPolicy.accepted(detections, preferSecondary = true)
        assertEquals(school, chosen)
        assertEquals("hazard:school", TrafficSignDisplayPolicy.next(null,
            TrafficSignDisplayObservation(requireNotNull(chosen), 1, "drive-test"), catalog)?.classId)
        assertEquals(numeric, TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(numeric)), preferSecondary = true))
        val end = candidate("maxspeed:end", TrafficSignSemantic(TrafficSignSemanticKind.MAXIMUM_SPEED_END))
        assertEquals(end, TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(end)), preferSecondary = true))
        assertEquals(numeric, TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(numeric),
            TrafficSignDetection(school.copy(classifierRawScore = .89))), preferSecondary = true))
    }

    @Test fun explicitNumberedEndsAndCityAliasesNormalizeWithoutTurning281IntoSpeedEnd() {
        for (speed in listOf(5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130)) {
            val action = candidate("DE:278-$speed").toAction("DE")
            assertEquals(TrafficSignActionKind.MAXIMUM_SPEED_END, action.kind)
            assertEquals(speed, action.valueKmh)
        }
        assertEquals(TrafficSignActionKind.NON_SPEED_RESTRICTION_END, candidate("DE:281").toAction("DE").kind)
        assertEquals(TrafficSignActionKind.ALL_RESTRICTIONS_END, candidate("no:end").toAction("DE").kind)
        assertEquals(TrafficSignActionKind.MOTORWAY_EXIT, candidate("motorway:end").toAction("DE").kind)
        assertEquals(TrafficSignActionKind.MOTORROAD_EXIT, candidate("trunk:end").toAction("DE").kind)
        for (alias in listOf("310", "DE:310", "city:start", "city_limit:start")) {
            val action = candidate(alias).toAction("DE")
            assertEquals(TrafficSignActionKind.CITY_ENTRY, action.kind)
            assertEquals(50, resolveDirectAction(action).speedKmh)
        }
        for (alias in listOf("311", "DE:311", "city:end", "city_limit:end")) {
            assertEquals(TrafficSignActionKind.CITY_EXIT, candidate(alias).toAction("DE").kind)
        }
        for (alias in listOf("DE:280", "DE:281", "no_overtaking:end", "no_overtaking:hgv:end", "no_overtaking:end:hgv")) {
            assertEquals(TrafficSignActionKind.NON_SPEED_RESTRICTION_END, candidate(alias, TrafficSignSemantic(TrafficSignSemanticKind.RESTRICTION_END)).toAction("DE").kind)
        }
        for (alias in listOf("DE:278-0", "DE:278-1", "DE:278-999", "DE:278-abc", "DE:278-1000", "DE:278oops", "DE:278:30", "278foo")) {
            assertEquals(TrafficSignActionKind.UNKNOWN, candidate(alias, TrafficSignSemantic(TrafficSignSemanticKind.RESTRICTION_END, 30)).toAction("DE").kind)
        }
        assertEquals(TrafficSignActionKind.UNKNOWN, candidate("classifier:310").toAction("DE").kind)
    }

    @Test fun publicationRetainsPresentationOnRouteOrCityGenerationChange() {
        val state = ConsumerUiState(trafficSignGeneration = 4, lastTrafficSignPictogram = catalog.pictogram("stop"))
        assertEquals("stop", state.withCurrentTrafficSignDisplayGeneration(4, 4).lastTrafficSignPictogram?.classId)
        val changed = state.copy(trafficSignGeneration = 5).withCurrentTrafficSignDisplayGeneration(4, 5)
        assertEquals("stop", changed.lastTrafficSignPictogram?.classId)
        assertEquals("stop", state.withCurrentTrafficSignDisplayGeneration(4, 5).lastTrafficSignPictogram?.classId)
        assertEquals(5L, changed.trafficSignGeneration)
    }

    @Test fun appliedBoundaryInvalidationKeepsLateFramesFromRestoringOldSecondary() {
        val gate=TrafficSignDisplayDeliveryGate()
        val at=Instant.parse("2026-10-21T12:00:00Z")
        assertTrue(gate.accept(observe("stop").copy(capturedAtUtc=at),1,"drive-test"))
        gate.invalidate(at.plusSeconds(2))
        assertFalse(gate.accept(observe("stop").copy(capturedAtUtc=at.plusSeconds(1)),1,"drive-test"))
        assertTrue(gate.accept(observe("give_way").copy(capturedAtUtc=at.plusSeconds(3)),1,"drive-test"))
    }

    private fun observe(id: String, semantic: TrafficSignSemantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN)) =
        TrafficSignDisplayObservation(candidate(id, semantic), 1, "drive-test")

    private fun candidate(id: String, semantic: TrafficSignSemantic = TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN)) = TrafficSignCandidate(
        rawClassId = id, rawLabel = id, semantic = semantic, rawScore = 0.95, calibratedConfidence = null,
        boundingBox = NormalizedTrafficSignBoundingBox(0.5, 0.2, 0.1, 0.2), proposalRawScore = 0.95, classifierRawScore = 0.95,
    )
}
