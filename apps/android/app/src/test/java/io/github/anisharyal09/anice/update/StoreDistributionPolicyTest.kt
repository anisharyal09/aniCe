// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies store-distribution manifest overrides strip self-update permissions and every update component.
package io.github.anisharyal09.anice.update

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Document
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

class StoreDistributionPolicyTest {
    private val androidNs = "http://schemas.android.com/apk/res/android"
    private val toolsNs = "http://schemas.android.com/tools"

    private fun locate(relative: String): File {
        val candidates = listOf(
            File("src/$relative"),
            File("app/src/$relative"),
            File("apps/android/app/src/$relative"),
        )
        return candidates.firstOrNull { it.isFile }
            ?: error("Could not locate src/$relative from ${File(".").absolutePath}")
    }

    private fun parse(file: File): Document {
        val factory = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
        return factory.newDocumentBuilder().parse(file)
    }

    private fun elements(doc: Document, tag: String): List<Element> {
        val nodes = doc.getElementsByTagName(tag)
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    @Test
    fun storeReleaseManifestRemovesSelfUpdatePermissionAndAllUpdateComponents() {
        val mainDoc = parse(locate("main/AndroidManifest.xml"))
        val storeDoc = parse(locate("storeRelease/AndroidManifest.xml"))

        for (permission in listOf(
            "android.permission.REQUEST_INSTALL_PACKAGES",
            "android.permission.RECEIVE_BOOT_COMPLETED",
        )) {
            val mainHasPermission = elements(mainDoc, "uses-permission").any {
                it.getAttributeNS(androidNs, "name") == permission
            }
            assertTrue("Expected main manifest to declare $permission", mainHasPermission)

            val storeRemovesPermission = elements(storeDoc, "uses-permission").any {
                it.getAttributeNS(androidNs, "name") == permission &&
                    it.getAttributeNS(toolsNs, "node") == "remove"
            }
            assertTrue(
                "storeRelease manifest must explicitly remove $permission with tools:node=\"remove\"",
                storeRemovesPermission,
            )
        }

        val componentTags = listOf("receiver", "service", "activity", "provider")
        val mainUpdateComponents = componentTags.flatMap { tag ->
            elements(mainDoc, tag)
                .map { tag to it.getAttributeNS(androidNs, "name") }
                .filter { (_, name) -> name.startsWith(".update.") || name.contains(".update.") }
        }.toSet()

        assertTrue(
            "Inventory floor failed: expected UpdateInstallReceiver, UpdateClockReceiver, and UpdateCheckService in main manifest; found $mainUpdateComponents",
            mainUpdateComponents.containsAll(
                setOf(
                    "receiver" to ".update.UpdateInstallReceiver",
                    "receiver" to ".update.UpdateClockReceiver",
                    "service" to ".update.UpdateCheckService",
                ),
            ),
        )

        val storeRemovedComponents = componentTags.flatMap { tag ->
            elements(storeDoc, tag)
                .filter { it.getAttributeNS(toolsNs, "node") == "remove" }
                .map { tag to it.getAttributeNS(androidNs, "name") }
        }.toSet()

        val missingRemovals = mainUpdateComponents - storeRemovedComponents
        assertEquals(
            "Every .update.* component in main/AndroidManifest.xml must be removed in storeRelease/AndroidManifest.xml",
            emptySet<Pair<String, String>>(),
            missingRemovals,
        )
    }
}
