package com.ps5controller.protocol

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.net.InetAddress
import java.net.ServerSocket

/**
 * Spec: FTPBrowser.swift (connect, load, rename, delete, duplicate, hold, paste, copy) plus
 * PLAN.md fix 5 (a shortcut whose CWD fails is shown as a file) and fix 6 (Copy and Duplicate
 * refuse a file bigger than the phone's free space, before any transfer). Against [FakeFtp].
 */
class FtpBrowserTest {
    @get:Rule val tmp = TemporaryFolder()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val ftp = FakeFtp()
    private val cache by lazy { tmp.newFolder("cache") }

    @After fun tearDown() { scope.cancel(); ftp.close() }

    private suspend fun connected(freeSpace: () -> Long = { Long.MAX_VALUE }): FtpBrowser {
        val browser = FtpBrowser(scope, cache, freeSpace)
        browser.saveSettings(host = "", port = ftp.port, username = "anonymous", password = "")
        browser.connect(selectedIP = "127.0.0.1")
        assertEquals(FtpBrowser.Phase.Ready, browser.phase.value)
        return browser
    }

    private fun FtpBrowser.item(name: String) = item(entries.value.first { it.name == name })

    /** Waits for the action started by run() to end, then returns the message it left. */
    private suspend fun FtpBrowser.awaitNotice(): String = withTimeout(10_000) {
        transferName.first { it == null }
        notice.first { it != null }!!
    }

    // connect: nothing on the port -> NotRunning (the screen then offers to send ftpsrv);
    // a server -> Ready, listing "/" (UTF-8 names intact).
    @Test(timeout = 20_000) fun connectFindsServerOrNotRunning() = runBlocking<Unit> {
        val closed = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        val browser = FtpBrowser(scope, cache)
        browser.saveSettings(host = "", port = closed, username = "anonymous", password = "")
        browser.connect(selectedIP = "127.0.0.1")
        assertEquals(FtpBrowser.Phase.NotRunning, browser.phase.value)

        ftp.file("/café.txt", "é".toByteArray())
        ftp.folder("/data")
        browser.saveSettings(host = "", port = ftp.port, username = "anonymous", password = "")
        browser.connect(selectedIP = "127.0.0.1")
        assertEquals(FtpBrowser.Phase.Ready, browser.phase.value)
        assertEquals("/", browser.path.value)
        assertEquals(listOf("data", "café.txt"), browser.entries.value.map { it.name })
    }

    // Fix 5: opening a shortcut whose CWD fails (it points to a file) shows it as a file, not an
    // error; a shortcut to a folder still opens as a folder.
    @Test(timeout = 20_000) fun shortcutThatIsNotAFolderOpensAsAFile() = runBlocking<Unit> {
        ftp.file("/data/target.bin", "bytes".toByteArray())
        ftp.link("/data/filelink", "/data/target.bin")
        ftp.folder("/data/dir")
        ftp.link("/data/dirlink", "/data/dir")
        val browser = connected()
        browser.load("/data")

        browser.open(browser.item("filelink"))
        assertEquals("/data", browser.path.value)
        assertFalse(browser.entries.value.first { it.name == "filelink" }.isFolder)
        assertFalse(browser.notice.value.orEmpty(), browser.notice.value.orEmpty().startsWith("Couldn't open"))

        browser.open(browser.item("dirlink"))
        assertEquals("/data/dirlink", browser.path.value)
    }

    // Fix 5 guard (supervisor): a shortcut that fails CWD and points under /dev, written absolute or
    // relative to its folder, stays a folder with the usual "Couldn't open" notice, so View/Download
    // (RETR on a device, which can hang the PS5) is never offered. "/devices" is not "/dev".
    @Test(timeout = 20_000) fun shortcutToADeviceIsNeverShownAsAFile() = runBlocking<Unit> {
        ftp.device("/dev/null")
        ftp.file("/devices/readme.txt", "x".toByteArray())
        ftp.link("/data/abs", "/dev/null")
        ftp.link("/data/rel", "../dev/null")
        ftp.device("/dev/zero")
        ftp.link("/data/dot", "./../dev/zero")
        ftp.link("/data/near", "../devices/readme.txt")
        val browser = connected()
        browser.load("/data")

        for (name in listOf("abs", "rel", "dot")) {
            browser.open(browser.item(name))
            assertEquals(name, "/data", browser.path.value)
            assertTrue(name, browser.entries.value.first { it.name == name }.isFolder)
            assertTrue(name, browser.notice.value.orEmpty().startsWith("Couldn't open /data/$name."))
        }
        browser.open(browser.item("near"))
        assertFalse(browser.entries.value.first { it.name == "near" }.isFolder)
        assertTrue(ftp.commands.none { it.startsWith("RETR") })
    }

    // The server overwrites on RNTO, so rename and move look first (case-insensitive) and never send RNFR onto a taken name.
    @Test(timeout = 20_000) fun renameAndMoveNeverOverwrite() = runBlocking<Unit> {
        ftp.file("/data/a.txt", "A".toByteArray())
        ftp.file("/data/b.txt", "B".toByteArray())
        ftp.file("/data/sub/A.TXT", "other".toByteArray())
        val browser = connected()
        browser.load("/data")

        browser.rename(browser.item("a.txt"), "B.txt")
        assertEquals("Renaming a.txt failed. B.txt already exists.", browser.awaitNotice())

        browser.hold(browser.item("a.txt"), toMove = true)
        browser.load("/data/sub")
        browser.paste()
        assertEquals("Moving a.txt failed. a.txt already exists there.", browser.awaitNotice())

        assertTrue(ftp.commandsStartingWith("RNFR").isEmpty())
        assertArrayEquals("A".toByteArray(), ftp.files["/data/a.txt"])
        assertArrayEquals("B".toByteArray(), ftp.files["/data/b.txt"])
        assertArrayEquals("other".toByteArray(), ftp.files["/data/sub/A.TXT"])
    }

    // Duplicate picks a free name, copies the exact bytes through the phone, writes nowhere else,
    // and leaves no temporary file on the phone.
    @Test(timeout = 20_000) fun duplicateWritesOnlyAFreeName() = runBlocking<Unit> {
        val game = elf(200_000)
        ftp.file("/data/game.elf", game)
        ftp.file("/data/game copy.elf", "old".toByteArray())
        val browser = connected()
        browser.load("/data")

        browser.duplicate(browser.item("game.elf"))
        assertEquals("Copied game.elf.", browser.awaitNotice())
        assertArrayEquals(game, ftp.files["/data/game copy 2.elf"])
        assertArrayEquals(game, ftp.files["/data/game.elf"])
        assertArrayEquals("old".toByteArray(), ftp.files["/data/game copy.elf"])
        assertEquals(listOf("STOR /data/game copy 2.elf"), ftp.commandsStartingWith("STOR"))
        assertTrue(cache.walk().none { it.isFile })
    }

    // Fix 6: a file bigger than the phone's free space is refused by Duplicate and by Copy/Paste,
    // with a message, before anything is read from or written to the PS5.
    @Test(timeout = 20_000) fun copyRefusesAFileBiggerThanFreeSpace() = runBlocking<Unit> {
        ftp.file("/data/big.bin", ByteArray(1000))
        ftp.folder("/data/other")
        val browser = connected(freeSpace = { 10L })
        browser.load("/data")

        browser.duplicate(browser.item("big.bin"))
        assertNotNull(browser.awaitNotice())

        browser.hold(browser.item("big.bin"), toMove = false)
        browser.load("/data/other")
        browser.paste()
        assertNotNull(browser.awaitNotice())

        for (verb in listOf("RETR", "STOR", "MKD")) assertEquals(verb, emptyList<String>(), ftp.commandsStartingWith(verb))
        assertEquals(setOf("/data/big.bin"), ftp.files.keys)
    }

    // Finding 1 (supervisor): a shortcut shown as a file lists only its target's path length as its
    // size, so fix 6 can't check it. Duplicate and Copy refuse it before any transfer; Move is still allowed.
    @Test(timeout = 20_000) fun shortcutShownAsAFileCannotBeCopied() = runBlocking<Unit> {
        ftp.file("/data/target.bin", ByteArray(5000))
        ftp.link("/data/filelink", "/data/target.bin")
        val browser = connected(freeSpace = { 1000L })   // more than the listed size (16), less than the file
        browser.load("/data")
        browser.open(browser.item("filelink"))
        val shortcut = browser.item("filelink")
        assertTrue(shortcut.entry.isLink && !shortcut.entry.isFolder)
        val refused = "Can't copy a shortcut: its real size is unknown."

        browser.duplicate(shortcut)
        assertEquals(refused, browser.awaitNotice())

        browser.hold(shortcut, toMove = false)
        assertEquals(refused, browser.notice.value)
        assertNull(browser.clipboard.value)

        browser.hold(shortcut, toMove = true)
        assertEquals(FtpBrowser.Clipboard(shortcut, isMove = true), browser.clipboard.value)

        for (verb in listOf("RETR", "STOR")) assertEquals(verb, emptyList<String>(), ftp.commandsStartingWith(verb))
        assertEquals(setOf("/data/target.bin"), ftp.files.keys)
    }

    // A folder can't be pasted inside itself (copy would nest copies until the depth limit).
    @Test(timeout = 20_000) fun folderCannotGoInsideItself() = runBlocking<Unit> {
        ftp.folder("/data/games/sub")
        val browser = connected()
        browser.load("/data")
        val games = browser.item("games")
        browser.load("/data/games/sub")
        for (move in listOf(false, true)) {
            browser.hold(games, toMove = move)
            browser.paste()
            assertEquals("A folder can't go inside itself.", browser.notice.value)
        }
        delay(300)
        assertTrue(ftp.commandsStartingWith("MKD").isEmpty() && ftp.commandsStartingWith("RNFR").isEmpty())
    }

    // Protected items (top-level folders, drives, /dev) can't be deleted or renamed: nothing is sent.
    @Test(timeout = 20_000) fun protectedItemsAreNeverChanged() = runBlocking<Unit> {
        ftp.file("/data/save.bin", "x".toByteArray())
        val browser = connected()
        val data = browser.item("data")
        assertTrue(data.isProtected)
        browser.delete(data)
        browser.rename(data, "data2")
        delay(500)
        assertNull(browser.transferName.value)
        for (verb in listOf("DELE", "RMD", "RNFR")) assertEquals(verb, emptyList<String>(), ftp.commandsStartingWith(verb))
        assertTrue("/data" in ftp.folders && "/data/save.bin" in ftp.files)
    }
}
