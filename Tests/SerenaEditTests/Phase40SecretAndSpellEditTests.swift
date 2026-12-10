import Synchronization
import Testing

@testable import SerenaEdit

@Suite("Phase 40 SecretString, InputBudget, & Spell Correction Editing")
struct Phase40SecretAndSpellEditTests {
  @Test("SecretString redacts description/debugDescription and compares in constant time")
  func secretStringRedactionAndConstantTimeEquals() {
    let empty = SecretString()
    let secret = SecretString("s3cr3t-p@ssw0rd!")
    let matching = SecretString("s3cr3t-p@ssw0rd!")
    let sameLenDiff = SecretString("s3cr3t-p@ssw0rd?")
    let diffLen = SecretString("short")

    #expect(empty.description == "<redacted>")
    #expect(empty.debugDescription == "<redacted>")
    #expect(secret.description == "<redacted>")
    #expect(secret.debugDescription == "<redacted>")
    #expect(String(describing: secret) == "<redacted>")
    #expect(String(reflecting: secret) == "<redacted>")

    #expect(secret.utf8Count == 16)
    #expect(!secret.isEmpty)
    #expect(secret.constantTimeEquals(secret))
    #expect(secret.constantTimeEquals(matching))
    #expect(secret.constantTimeEquals("s3cr3t-p@ssw0rd!"))
    #expect(!secret.constantTimeEquals(sameLenDiff))
    #expect(!secret.constantTimeEquals(diffLen))
    #expect(!secret.constantTimeEquals(empty))

    let firstByte = secret.withUTF8Span { span -> UInt8 in
      span.count > 0 ? span[0] : 0
    }
    #expect(firstByte == UInt8(ascii: "s"))
  }

  @Test("SecretString zeroes bytes on clear, shrinkage, deleteBackward, consuming init, deinit")
  func secretStringZeroizationLifecycle() {
    var sourceBytes = Array("top-secret-token".utf8)
    let consumed = SecretString(consumingUTF8Bytes: &sourceBytes)
    #expect(sourceBytes.isEmpty)
    #expect(consumed.constantTimeEquals("top-secret-token"))

    // Replace with shorter value zeroes vacated tail bytes.
    let beforeShrink = consumed.totalBytesWiped
    consumed.replaceAll(with: "ok😀")
    #expect(consumed.totalBytesWiped > beforeShrink)
    #expect(consumed.constantTimeEquals("ok😀"))

    // deleteBackward removes entire 4-byte UTF-8 emoji scalar and zeroes those 4 bytes.
    let beforeDel = consumed.totalBytesWiped
    consumed.deleteBackward()
    #expect(consumed.constantTimeEquals("ok"))
    #expect(consumed.totalBytesWiped - beforeDel == 4)

    // clear() zeroes entire capacity.
    let beforeClear = consumed.totalBytesWiped
    consumed.clear()
    #expect(consumed.isEmpty && consumed.utf8Count == 0)
    #expect(consumed.totalBytesWiped > beforeClear)

    // deinit zeroes and deallocates owned storage.
    let deinitWiped = Mutex<Int>(0)
    do {
      let scoped = SecretString("ephemeral-key-1234567890") { wiped in
        deinitWiped.withLock { $0 += wiped }
      }
      #expect(scoped.utf8Count == 24)
    }
    #expect(deinitWiped.withLock { $0 } >= 24)
  }

  @Test("InputBudget clamps paste bombs and total document bytes on UTF-8 scalar boundaries")
  func inputBudgetUTF8SafeClamping() {
    var edit = TextEdit(text: "hi ")
    let budget = InputBudget(maxBytes: 12, maxSingleInsertBytes: 7, maxUndoEntries: 4)

    // "ab🚀cd" is 2 + 4 + 2 = 8 bytes (> maxSingleInsertBytes=7).
    // Clamping to 7 bytes fits "ab🚀c" (2 + 4 + 1 = 7 bytes) without splitting 🚀!
    let r1 = edit.applyBudgetedInsert("ab🚀cd", budget: budget, at: .seconds(1))
    #expect(r1.insertedBytes == 7)
    #expect(r1.wasTruncated)
    #expect(r1.truncatedBytes == 1)
    #expect(edit.text == "hi ab🚀c")

    // Remaining document budget is 12 - 10 = 2 bytes. Inserting "😀x" (4 + 1 bytes) cannot fit
    // the 4-byte emoji without splitting it, so 0 bytes are inserted cleanly!
    let r2 = edit.applyBudgetedInsert("😀x", budget: budget, at: .seconds(2))
    #expect(r2.insertedBytes == 0)
    #expect(r2.wasTruncated)
    #expect(edit.text == "hi ab🚀c")

    // ASCII "xy!" fits 2 bytes ("xy") to reach exact maxBytes = 12.
    let r3 = edit.applyBudgetedInsert("xy!", budget: budget, at: .seconds(3))
    #expect(r3.insertedBytes == 2)
    #expect(r3.wasTruncated)
    #expect(edit.text == "hi ab🚀cxy")
    #expect(edit.text.utf8.count == 12)
  }

  @Test("TextEdit.applySpellCorrection replaces UTF-8 span with caret adjust and undo round-trip")
  func spellCorrectionEditAndUndo() {
    // Start with caret inside the misspelled word (byte 9) to prove caret adjustment.
    var edit = TextEdit(text: "café helllo wrld", selection: .caret(9))
    let span = SpellCheckSquiggleSpan(byteRange: 6..<12, word: "helllo", suggestions: ["hello"])
    #expect(span.byteRange == 6..<12)
    #expect(span.suggestions == ["hello"])

    let applied = edit.applySpellCorrection(
      byteRange: span.byteRange, replacement: "hello", at: .seconds(10)
    )
    #expect(applied)
    #expect(edit.text == "café hello wrld")
    #expect(edit.selection == TextSelection.caret(11))

    // Undo restores the original misspelled text cleanly.
    edit.apply(.undo)
    #expect(edit.text == "café helllo wrld")

    // Redo reapplies the correction cleanly.
    edit.apply(.redo)
    #expect(edit.text == "café hello wrld")

    // Out-of-bounds byte range is rejected safely without mutating the document.
    let invalid = edit.applySpellCorrection(
      byteRange: 0..<999, replacement: "x", at: .seconds(11)
    )
    #expect(!invalid)
    #expect(edit.text == "café hello wrld")
  }
}
