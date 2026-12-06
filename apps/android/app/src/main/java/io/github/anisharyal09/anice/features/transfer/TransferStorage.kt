// SPDX-License-Identifier: GPL-3.0-or-later
// Owns destination grants, received-file I/O, hashing, naming and publication.

package io.github.anisharyal09.anice.features.transfer

import android.net.Uri
import android.os.ParcelFileDescriptor
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.file.AccessDeniedException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import io.github.anisharyal09.anice.infrastructure.session.SessionTiming
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import android.content.Context
import android.content.Intent
import android.provider.DocumentsContract
import android.content.ContentValues
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.content.SharedPreferences
import io.github.anisharyal09.anice.infrastructure.identity.DeviceIdentity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue

// Shared across receiver instances; storage mutexes retain state ownership across suspension.
internal val transferReceiveDispatcher = Dispatchers.IO.limitedParallelism(1)

internal class TransferReceiveStorage(
    private val folder: File,
    private val destination: TransferReceiveDestination?,
    private val ioDispatcher: CoroutineDispatcher = transferReceiveDispatcher,
    /** The link primitive, so a destination that cannot hold hard links is verifiable without one. */
    private val link: (target: File, owned: File) -> Unit = { target, owned -> Files.createLink(target.toPath(), owned.toPath()) },
) {
    private val mutex = Mutex()
    private var stream: FileOutputStream? = null
    private var partial: File? = null
    private var document: Uri? = null
    private val digest by lazy { MessageDigest.getInstance("SHA-256") }
    private var preservePartial = false

    private suspend inline fun <T> onStorage(event: String, bytes: Int = 0, crossinline action: () -> T): T {
        val queued = SessionTiming.start()
        return withContext(ioDispatcher) {
            mutex.withLock {
                if (queued != 0L) SessionTiming.end(this@TransferReceiveStorage, "storage_wait_$event", queued, bytes, direction = "receive")
                val started = SessionTiming.start()
                try { action() }
                finally { if (started != 0L) SessionTiming.end(this@TransferReceiveStorage, "storage_$event", started, bytes, direction = "receive") }
            }
        }
    }

    suspend fun create(batch: String, file: String): Pair<File?, Uri?> = onStorage("create") {
        check(stream == null)
        val name = ".anice-$batch-$file-${UUID.randomUUID()}.part"
        if (destination != null) {
            val uri = destination.create(name)
            document = uri
            stream = ParcelFileDescriptor.AutoCloseOutputStream(destination.descriptor(uri))
        } else {
            if (!folder.isDirectory && !folder.mkdirs()) throw IOException("Cannot create destination folder")
            val owned = File(folder, name)
            if (!owned.createNewFile()) throw IOException("Partial file already exists")
            partial = owned
            stream = FileOutputStream(owned)
        }
        Pair(partial, document)
    }

    suspend fun restore(batch: String, file: String, path: String, uri: String, length: Long): Pair<File?, Uri?> = onStorage("restore") {
        check(stream == null && length >= 0)
        val prefix = ".anice-$batch-$file-"
        val input = if (destination != null) {
            val documentUri = Uri.parse(uri)
            if (!destination.ownsPartial(documentUri, prefix)) throw IOException("Retained document is unavailable")
            document = documentUri
            destination.read(documentUri)
        } else {
            val owned = File(path)
            if (owned.parentFile?.canonicalFile != folder.canonicalFile || !owned.name.startsWith(prefix) ||
                !owned.name.endsWith(".part") || Files.isSymbolicLink(owned.toPath()) || !owned.isFile) {
                throw IOException("Retained partial is unavailable")
            }
            partial = owned
            FileInputStream(owned)
        }
        input.use {
            var remaining = length
            val buffer = ByteArray(131072)
            while (remaining > 0) {
                val count = it.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                if (count <= 0) throw IOException("Retained partial ended before its checkpoint")
                digest.update(buffer, 0, count); remaining -= count
            }
        }
        stream = document?.let { ParcelFileDescriptor.AutoCloseOutputStream(destination!!.descriptor(it)) }
            ?: FileOutputStream(partial, true)
        stream!!.channel.truncate(length)
        stream!!.channel.position(length)
        Pair(partial, document)
    }

    suspend fun write(bytes: ByteArray) = onStorage("write", bytes.size) {
        val output = stream ?: throw IOException("Received file is closed")
        output.write(bytes)
        digest.update(bytes)
    }

    /** Pushes retained bytes to the provider before they are read back for resume verification. */
    suspend fun flush() = onStorage("flush") {
        stream?.fd?.sync()
    }

    suspend fun fileIdentity(): String = onStorage("fileIdentity") {
        partial?.let { identity(it) } ?: ""
    }

    suspend fun hasVerifiedPartial(): Boolean = onStorage("hasVerifiedPartial") {
        preservePartial && (partial != null || document != null)
    }

    companion object {
        private fun identity(file: File): String = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java,
            LinkOption.NOFOLLOW_LINKS).fileKey()?.toString() ?: ""

        fun discardOwned(folder: File, path: String, batch: String, file: String) {
            val owned = File(path)
            if (!owned.exists()) return
            if (owned.parentFile?.canonicalFile != folder.canonicalFile ||
                !owned.name.startsWith(".anice-$batch-$file-") || !owned.name.endsWith(".part") ||
                Files.isSymbolicLink(owned.toPath())) throw IOException("Unrecognized retained partial")
            Files.delete(owned.toPath())
        }

        fun published(folder: File, file: TransferFile, fileIdentity: String): Boolean {
            var ambiguous = false
            var checked = 0
            for (suffix in 0 until TransferNaming.MAXIMUM_SUFFIX) {
                val target = File(folder, TransferNaming.suffixed(file.name, suffix))
                if (!target.isFile || Files.isSymbolicLink(target.toPath())) continue
                val owned = fileIdentity.isNotEmpty() && identity(target) == fileIdentity
                if (target.length() != file.size) {
                    if (owned) throw IOException("Published file size changed")
                    continue
                }
                if (!owned && ++checked > 32) { ambiguous = true; continue }
                val digest = MessageDigest.getInstance("SHA-256")
                FileInputStream(target).use { input ->
                    val buffer = ByteArray(131072)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (count == 0) throw IOException("Published file made no progress")
                        digest.update(buffer, 0, count)
                    }
                }
                if (!digest.digest().contentEquals(file.sha256)) {
                    if (owned) throw IOException("Published file hash changed")
                    continue
                }
                if (owned) return true
                ambiguous = true
            }
            if (ambiguous) throw IOException("The file may already be saved. Check the destination before sending it again.")
            return false
        }
    }

    /**
     * Hashes exactly [length] bytes of the retained partial after flushing it. The partial is read
     * back rather than trusted from memory so a provider that lost or reordered bytes cannot be
     * resumed from a corrupt offset. A receiver-initiated continuation sends this digest so the
     * sender can prove its own source prefix before switching transports.
     */
    suspend fun prefixDigest(length: Long): ByteArray = onStorage("prefixDigest") {
        val output = stream ?: throw IOException("Received file is closed")
        output.fd.sync()
        val input = partial?.let { FileInputStream(it) }
            ?: document?.let { destination!!.read(it) }
            ?: throw IOException("Received file is closed")
        val actual = MessageDigest.getInstance("SHA-256")
        input.use { source ->
            var remaining = length
            val buffer = ByteArray(131072)
            while (remaining > 0) {
                val count = source.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                if (count < 0) throw IOException("Partial ended before the retained offset")
                if (count == 0) throw IOException("Partial file made no progress")
                actual.update(buffer, 0, count)
                remaining -= count
            }
        }
        actual.digest()
    }

    /** Verifies that the retained partial still begins with the sender's [length]-byte prefix. */
    suspend fun matchesPrefix(length: Long, expected: ByteArray): Boolean =
        prefixDigest(length).contentEquals(expected)

    suspend fun finish(file: TransferFile): ByteArray = onStorage("finish") {
        val actual = digest.digest()
        if (!actual.contentEquals(file.sha256)) throw IOException("Hash mismatch")
        // Preserve a potentially intact partial on I/O failure so recovery can verify it again.
        preservePartial = true
        val output = stream ?: throw IOException("Received file is closed")
        output.fd.sync()
        output.close()
        stream = null
        document?.let { uri ->
            val target = requireNotNull(destination)
            // A successful write and the in-memory hash don't prove what a provider saved.
            if (!target.read(uri).use { it.matchesFile(file) }) {
                preservePartial = false
                throw IOException("The saved data does not match the transfer. Send the original file again.")
            }
            target.finish(uri, file.name)
            document = null
        }
        partial?.let { owned ->
            publish(folder, file.name, owned)
            partial = null
        }
        actual
    }

    /**
     * Publishes the verified partial under a name that does not overwrite an existing file.
     * The link is what decides the name, so two publications cannot both win the same one and there
     * is no check-then-act window. A destination that cannot hold hard links publishes by copying
     * instead: the digest is verified before this method runs, so a copy cannot publish unverified
     * bytes, and publication is non-overwriting in both modes.
     */
    private fun publish(folder: File, name: String, owned: File) {
        var suffix = 0
        var copying = false
        while (suffix < TransferNaming.MAXIMUM_SUFFIX) {
            val target = File(folder, TransferNaming.suffixed(name, suffix))
            try {
                if (copying) Files.copy(owned.toPath(), target.toPath())
                else link(target, owned)
                Files.delete(owned.toPath())
                return
            } catch (_: FileAlreadyExistsException) {
                suffix++
            } catch (error: AccessDeniedException) {
                throw IOException("Destination cannot publish files exclusively", error)
            } catch (error: Exception) {
                // A hard link is an implementation detail of this folder, not a requirement of the
                // transfer, so an unsupported link falls back to one copy. Whatever the copy also
                // rejects is reported rather than swallowed.
                if (copying) throw IOException("Cannot publish the received file.", error)
                copying = true
                suffix = 0
            }
        }
        throw IOException("Cannot find an unused name for \"$name\".")
    }

    suspend fun discard() = onStorage("discard") {
        try { stream?.close() } finally { stream = null }
        if (!preservePartial) {
            partial?.let { if (it.exists() && !it.delete()) throw IOException("Cannot remove partial file") }
            document?.let { destination!!.delete(it) }
        }
    }
}

// MARK: - Destination grants

internal interface TransferReceiveDestination {
    val backend: String
    val tree: Uri? get() = null
    val ownedModes: Int get() = 0
    fun preflight(bytes: Long)
    fun create(name: String): Uri
    fun descriptor(uri: Uri): ParcelFileDescriptor
    fun read(uri: Uri): InputStream
    fun ownsPartial(uri: Uri, prefix: String): Boolean
    fun isPublished(uri: Uri, file: TransferFile): Boolean
    fun finish(uri: Uri, name: String)
    fun delete(uri: Uri)
    fun close()
}

internal class TransferDestinationPreferences(private val context: Context) {
    private val preferences: SharedPreferences = context.getSharedPreferences("transfer_preferences", Context.MODE_PRIVATE)
    val hasCustomDestination: Boolean get() = preferences.contains(TREE_KEY)
    fun storedTree(): Uri? = preferences.getString(TREE_KEY, null)?.let(Uri::parse)

    fun savedTree(): Uri? {
        if (!hasCustomDestination) return null
        val tree = storedTree()
            ?: throw IOException("The saved folder is unavailable. Choose another folder or reset to Downloads/aniCe.")
        val modes = preferences.getInt(MODES_KEY, 0)
        val granted = context.contentResolver.persistedUriPermissions.firstOrNull { it.uri == tree }
        val actual = granted?.let {
            (if (it.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
                (if (it.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
        } ?: 0
        if (modes != (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION) || actual and modes != modes) {
            throw IOException("Access to the saved folder has expired. Choose another folder or reset to Downloads/aniCe.")
        }
        return tree
    }

    fun summary(): String {
        if (!hasCustomDestination) return "Downloads/aniCe"
        return try {
            val tree = savedTree() ?: return "Unavailable folder"
            val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
            context.contentResolver.query(root, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0)?.takeIf { it.isNotBlank() } else null
            } ?: "Unavailable folder"
        } catch (_: Exception) {
            "Unavailable folder"
        }
    }

    fun savedModes(): Int = preferences.getInt(MODES_KEY, 0)

    fun selection(): TransferReceiveDestinationSelection = TransferReceiveDestinationSelection(
        tree = preferences.getString(TREE_KEY, null)?.let(Uri::parse),
        modes = preferences.getInt(MODES_KEY, 0)
    )

    fun create(selection: TransferReceiveDestinationSelection): TransferReceiveDestination =
        selection.tree?.let { TransferDestination(context, it, selection.modes) }
            ?: MediaStoreTransferDestination(context)

    fun save(tree: Uri, modes: Int) {
        preferences.edit().putString(TREE_KEY, tree.toString()).putInt(MODES_KEY, modes).apply()
    }

    fun reset(): Uri? {
        val previous = preferences.getString(TREE_KEY, null)?.let(Uri::parse)
        preferences.edit().remove(TREE_KEY).remove(MODES_KEY).apply()
        return previous
    }

    companion object {
        private const val TREE_KEY = "transfer.receiveDestination.tree"
        private const val MODES_KEY = "transfer.receiveDestination.modes"
    }
}

internal data class TransferReceiveDestinationSelection(val tree: Uri?, val modes: Int)

/** Auto-receive consent is local to one trusted peer; defaults on when backed by storage unless opted out. */
class TransferAutoReceivePreferences(
    private val storage: SharedPreferences? = null,
    private val defaultEnabled: Boolean = storage != null,
) {
    private val values = mutableMapOf<String, Boolean>()
    private val prefix = "transfer.autoReceive."
    var revision by mutableIntStateOf(0)
        private set

    fun key(peer: DeviceIdentity) = prefix + peer.deviceId + ":" + peer.fingerprint
    fun enabled(peer: DeviceIdentity): Boolean {
        val k = key(peer)
        return values[k] ?: if (storage?.contains(k) == true) storage.getBoolean(k, defaultEnabled) else defaultEnabled
    }

    fun set(peer: DeviceIdentity, enabled: Boolean) {
        val key = key(peer)
        values[key] = enabled
        // Keep opt-outs explicit so changing the default never affects an existing peer.
        storage?.edit()?.putBoolean(key, enabled)?.apply()
        revision++
    }

    fun enableForNewPeer(peer: DeviceIdentity) = set(peer, true)

    fun prune(peers: List<DeviceIdentity>) {
        val keep = peers.map(::key).toSet()
        values.keys.retainAll(keep)
        storage?.edit()?.also { editor ->
            storage.all.keys.filter { it.startsWith(prefix) && it !in keep }.forEach(editor::remove)
        }?.apply()
        revision++
    }

    fun clear() {
        values.clear()
        storage?.edit()?.also { editor ->
            storage.all.keys.filter { it.startsWith(prefix) }.forEach(editor::remove)
        }?.apply()
        revision++
    }
}

internal class TransferDestination(
    context: Context,
    override val tree: Uri,
    modes: Int,
    override val ownedModes: Int = 0,
) : TransferReceiveDestination {
    private val resolver = context.contentResolver
    private val flags = modes and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
    override val backend = "documentTree"
    private val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
    private var closed = false

    init {
        require(ownedModes and flags.inv() == 0) { "Invalid retained folder grant." }
        require(flags == (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)) {
            "The folder must grant read and write access."
        }
        require(tree.authority in setOf("com.android.externalstorage.documents", "com.android.providers.downloads.documents")) {
            "Choose a folder from local device storage; this provider is not supported."
        }
    }

    override fun preflight(bytes: Long) {
        var probe = create(".anice-probe-${UUID.randomUUID()}")
        try {
            descriptor(probe).use { fd ->
                android.system.Os.write(fd.fileDescriptor, byteArrayOf(42), 0, 1)
                android.system.Os.fsync(fd.fileDescriptor)
                android.system.Os.lseek(fd.fileDescriptor, 0, android.system.OsConstants.SEEK_SET)
                val sample = ByteArray(1)
                if (android.system.Os.read(fd.fileDescriptor, sample, 0, 1) != 1 || sample[0] != 42.toByte()) {
                    throw IOException("This folder cannot read back received data.")
                }
                val space = android.system.Os.fstatvfs(fd.fileDescriptor)
                val available = space.f_bavail.toDouble() * space.f_frsize
                if (bytes.toDouble() + 64 * 1048576 > available) throw IOException("Not enough free space; 64 MiB must remain available.")
            }
            probe = DocumentsContract.renameDocument(resolver, probe, ".anice-probe-renamed-${UUID.randomUUID()}")
                ?: throw IOException("This folder cannot rename received files. Choose another local folder.")
        } finally {
            if (!DocumentsContract.deleteDocument(resolver, probe)) throw IOException("This folder cannot delete partial files.")
        }
    }

    override fun create(name: String): Uri = DocumentsContract.createDocument(resolver, root, "application/octet-stream", name)
        ?: throw IOException("Cannot create a partial file in this folder.")

    override fun descriptor(uri: Uri): ParcelFileDescriptor = resolver.openFileDescriptor(uri, "rw")
        ?: throw IOException("Cannot open the received document.")

    override fun read(uri: Uri): InputStream = resolver.openInputStream(uri)
        ?: throw IOException("Cannot read the received document.")

    override fun ownsPartial(uri: Uri, prefix: String): Boolean {
        if (uri.authority != tree.authority) return false
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(root))
        resolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { rows ->
            while (rows.moveToNext()) {
                if (rows.getString(0) == DocumentsContract.getDocumentId(uri)) {
                    val name = rows.getString(1) ?: return false
                    return name.startsWith(prefix) && name.endsWith(".part")
                }
            }
        }
        return false
    }

    override fun isPublished(uri: Uri, file: TransferFile): Boolean {
        if (uri.authority != tree.authority) return false
        var name: String? = null
        var size = -1L
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(root))
        resolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_SIZE), null, null, null)?.use { cursor ->
            val sizeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            while (cursor.moveToNext()) {
                if (cursor.getString(0) == DocumentsContract.getDocumentId(uri)) {
                    name = cursor.getString(1)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) size = cursor.getLong(sizeIndex)
                    break
                }
            }
        } ?: return false
        val publishedName = name ?: return false
        if (!TransferNaming.matches(publishedName, file.name) ||
            (size >= 0 && size != file.size)) return false
        return read(uri).use { it.matchesFile(file) }
    }

    override fun finish(uri: Uri, name: String) {
        val taken = existingNames()
        var suffix = 0
        while (suffix < TransferNaming.MAXIMUM_SUFFIX) {
            val candidate = TransferNaming.suffixed(name, suffix)
            if (candidate !in taken) {
                // SAF has no exclusive rename-if-absent: the listing taken above *is* this file's
                // collision check, and a rename that fails for any other reason is reported as a
                // provider failure rather than retried as if it were a collision. A taken name
                // advances the suffix instead, so nothing here overwrites an existing document.
                DocumentsContract.renameDocument(resolver, uri, candidate)
                    ?: throw IOException("Cannot finalize the received file. The provider refused renaming.")
                return
            }
            suffix++
        }
        throw IOException("Cannot find an unused name for \"$name\".")
    }

    /**
     * Display names already present in the destination folder.
     * Receiving a file must not fail on a name that is already in use, so a collision is resolved by
     * suffixing here and never by overwriting the existing document or discarding a transfer that has
     * already been received and verified.
     */
    private fun existingNames(): Set<String> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(root))
        val names = mutableSetOf<String>()
        resolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) cursor.getString(0)?.let(names::add)
        } ?: throw IOException("Cannot check destination filenames.")
        return names
    }

    override fun delete(uri: Uri) { if (!DocumentsContract.deleteDocument(resolver, uri)) throw IOException("Cannot remove partial document.") }

    override fun close() {
        if (closed) return
        closed = true
        if (ownedModes != 0) resolver.releasePersistableUriPermission(tree, ownedModes)
    }
}

/** Writes into app-owned pending Downloads rows and publishes them only after verification. */
internal class MediaStoreTransferDestination(context: Context) : TransferReceiveDestination {
    private val resolver = context.contentResolver
    override val backend = "mediaStore"
    private val relativePath = "${Environment.DIRECTORY_DOWNLOADS}/aniCe/"

    override fun preflight(bytes: Long) {
        val available = StatFs(Environment.getExternalStorageDirectory().path).availableBytes
        if (bytes > available || available - bytes < 64L * 1024 * 1024) {
            throw IOException("Not enough free space; 64 MiB must remain available.")
        }
        val probe = create(".anice-probe-${UUID.randomUUID()}.part")
        try {
            descriptor(probe).use { fd ->
                android.system.Os.write(fd.fileDescriptor, byteArrayOf(42), 0, 1)
                android.system.Os.fsync(fd.fileDescriptor)
                android.system.Os.lseek(fd.fileDescriptor, 0, android.system.OsConstants.SEEK_SET)
                val sample = ByteArray(1)
                if (android.system.Os.read(fd.fileDescriptor, sample, 0, 1) != 1 || sample[0] != 42.toByte()) {
                    throw IOException("Downloads cannot read back received data.")
                }
            }
        } finally { delete(probe) }
    }

    override fun create(name: String): Uri {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream")
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        return resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException("Cannot create a pending file in Downloads/aniCe.")
    }

    override fun descriptor(uri: Uri): ParcelFileDescriptor = resolver.openFileDescriptor(uri, "rw")
        ?: throw IOException("Cannot open the received file.")

    override fun read(uri: Uri): InputStream = resolver.openInputStream(uri)
        ?: throw IOException("Cannot read the received file.")

    override fun ownsPartial(uri: Uri, prefix: String): Boolean = row(uri)?.let { row ->
        // MediaStore can prefix a leading dot with an underscore when it creates the row.
        row.pending && row.path == relativePath && row.name.endsWith(".part") &&
            (row.name.startsWith(prefix) || row.name.startsWith("_$prefix"))
    } == true

    override fun isPublished(uri: Uri, file: TransferFile): Boolean {
        val row = row(uri) ?: return false
        if (row.pending || row.path != relativePath || !TransferNaming.matches(row.name, file.name) || row.size != file.size) return false
        return read(uri).use { it.matchesFile(file) }
    }

    override fun finish(uri: Uri, name: String) {
        val partial = row(uri) ?: throw IOException("The pending Downloads file is unavailable.")
        if (!partial.pending || partial.path != relativePath || !partial.name.endsWith(".part")) {
            throw IOException("The pending Downloads file changed before it could be published.")
        }
        val existing = existingNames()
        val extension = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
        val mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
        for (suffix in 0 until TransferNaming.MAXIMUM_SUFFIX) {
            val candidate = TransferNaming.suffixed(name, suffix)
            if (candidate in existing) continue
            val changed = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, candidate)
                // The pending .part is generic; publish recognized types with the final name.
                mimeType?.let { put(MediaStore.MediaColumns.MIME_TYPE, it) }
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }
            if (resolver.update(uri, changed, null, null) == 1) return
            throw IOException("Cannot publish the verified file in Downloads/aniCe.")
        }
        throw IOException("Cannot find an unused name for \"$name\".")
    }

    override fun delete(uri: Uri) {
        if (resolver.delete(uri, null, null) == 0 && row(uri) != null) throw IOException("Cannot remove the pending file.")
    }

    override fun close() = Unit

    private data class Row(val name: String, val path: String, val pending: Boolean, val size: Long)

    private fun row(uri: Uri): Row? = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME,
        MediaStore.MediaColumns.RELATIVE_PATH, MediaStore.MediaColumns.IS_PENDING, MediaStore.MediaColumns.SIZE), null, null, null)?.use { cursor ->
        if (!cursor.moveToFirst()) return@use null
        Row(cursor.getString(0) ?: "", cursor.getString(1) ?: "", cursor.getInt(2) != 0, cursor.getLong(3))
    }

    private fun existingNames(): Set<String> {
        val names = mutableSetOf<String>()
        resolver.query(MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), "${MediaStore.MediaColumns.RELATIVE_PATH} = ?",
            arrayOf(relativePath), null)?.use { cursor -> while (cursor.moveToNext()) cursor.getString(0)?.let(names::add) }
            ?: throw IOException("Cannot check Downloads filenames.")
        return names
    }
}

private fun InputStream.matchesFile(file: TransferFile): Boolean {
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(131072)
    var remaining = file.size
    while (remaining > 0) {
        val count = read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
        if (count < 0) return false
        if (count == 0) throw IOException("Received file read made no progress")
        digest.update(buffer, 0, count)
        remaining -= count
    }
    return read() == -1 && digest.digest().contentEquals(file.sha256)
}

// MARK: - Collision-safe naming

/**
 * Received files are never allowed to overwrite an existing file, and a completed, verified
 * transfer is never allowed to be discarded because its name was taken. Both receive paths resolve
 * that by suffixing, so the rule lives here rather than being restated per path.
 */
internal object TransferNaming {
    /** Bounds suffix search so a provider that always reports a name as taken cannot spin. */
    const val MAXIMUM_SUFFIX = 10000

    /**
     * [name] for suffix `0`, otherwise `base (suffix).ext`.
     * A leading dot is part of the name, not an extension separator, so `.part` keeps no extension.
     */
    fun suffixed(name: String, suffix: Int): String {
        if (suffix == 0) return name
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        return "$base ($suffix)$ext"
    }

    fun matches(candidate: String, name: String): Boolean =
        candidate == name || (1 until MAXIMUM_SUFFIX).any { candidate == suffixed(name, it) }
}
