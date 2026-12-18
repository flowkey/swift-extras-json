
@usableFromInline struct DocumentReader {
    @usableFromInline let array: [UInt8]
    @usableFromInline let count: Int

    @usableFromInline /* private(set) */ var index: Int = -1
    @usableFromInline /* private(set) */ var value: UInt8?

    @inlinable init<Bytes: Collection>(bytes: Bytes) where Bytes.Element == UInt8 {
        if let array = bytes as? [UInt8] {
            self.array = array
        } else {
            self.array = Array(bytes)
        }

        self.count = self.array.count
    }

    @inlinable subscript(bounds: Range<Int>) -> ArraySlice<UInt8> {
        self.array[bounds]
    }

    @inlinable mutating func read() -> (UInt8, Int)? {
        guard self.index < self.count - 1 else {
            self.value = nil
            self.index = self.array.endIndex
            return nil
        }

        self.index += 1
        self.value = self.array[self.index]

        return (self.value!, self.index)
    }

    @inlinable func remainingBytes(from index: Int) -> ArraySlice<UInt8> {
        self.array.suffix(from: index)
    }

    @usableFromInline enum EscapedSequenceError: Swift.Error {
        case expectedLowSurrogateUTF8SequenceAfterHighSurrogate(index: Int)
        case unexpectedEscapedCharacter(ascii: UInt8, index: Int)
        case couldNotCreateUnicodeScalarFromUInt32(index: Int, unicodeScalarValue: UInt32)
        case jsonError(JSONError)
    }

    @inlinable mutating func readUTF8StringTillNextUnescapedQuote() throws(JSONError) -> String {
        precondition(self.value == UInt8(ascii: "\""), "Expected to have read a quote character last")
        // A string without escapes is made straight from the document's bytes.
        let start = self.index + 1
        let position = self.indexOfQuoteBackslashOrControlCharacter(from: start)
        if position < self.count && self.array[position] == UInt8(ascii: "\"") {
            self.index = position
            return self.makeStringFast(self.array[start..<position])
        }

        var bytes: [UInt8] = []
        try readUnescapedBytesTillNextUnescapedQuote(into: &bytes)
        return self.makeStringFast(bytes)
    }

    // can be removed as soon https://bugs.swift.org/browse/SR-12126 and
    // https://bugs.swift.org/browse/SR-12125 has landed.
    // Thanks @weissi for making my code fast!
    @inlinable func makeStringFast<Bytes: Collection>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        if let string = bytes.withContiguousStorageIfAvailable({ String(decoding: $0, as: Unicode.UTF8.self) }) {
            return string
        } else {
            return String(decoding: bytes, as: Unicode.UTF8.self)
        }
    }

    @inlinable mutating func parseEscapeSequence() throws(EscapedSequenceError) -> (String, Int) {
        guard let (byte, index) = read() else {
            throw .jsonError(.unexpectedEndOfFile)
        }

        switch byte {
        case 0x22: return ("\"", index)
        case 0x5C: return ("\\", index)
        case 0x2F: return ("/", index)
        case 0x62: return ("\u{08}", index) // \b
        case 0x66: return ("\u{0C}", index) // \f
        case 0x6E: return ("\u{0A}", index) // \n
        case 0x72: return ("\u{0D}", index) // \r
        case 0x74: return ("\u{09}", index) // \t
        case 0x75:
            let (character, newIndex) = try parseUnicodeSequence()
            return (String(character), newIndex)
        default:
            throw .unexpectedEscapedCharacter(ascii: byte, index: index)
        }
    }

    @inlinable mutating func parseUnicodeSequence() throws(EscapedSequenceError) -> (Unicode.Scalar, Int) {
        // we build this for utf8 only for now.
        let bitPattern = try parseUnicodeHexSequence()

        // check if high surrogate
        let isFirstByteHighSurrogate = bitPattern & 0xFC00 // nil everything except first six bits
        if isFirstByteHighSurrogate == 0xD800 {
            // if we have a high surrogate we expect a low surrogate next
            let highSurrogateBitPattern = bitPattern
            guard let (escapeChar, _) = read(),
                  let (uChar, _) = read()
            else {
                throw .jsonError(.unexpectedEndOfFile)
            }

            guard escapeChar == UInt8(ascii: #"\"#), uChar == UInt8(ascii: "u") else {
                throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(index: self.index)
            }

            let lowSurrogateBitBattern = try parseUnicodeHexSequence()
            let isSecondByteLowSurrogate = lowSurrogateBitBattern & 0xFC00 // nil everything except first six bits
            guard isSecondByteLowSurrogate == 0xDC00 else {
                // we are in an escaped sequence. for this reason an output string must have
                // been initialized
                throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(index: self.index)
            }

            let highValue = UInt32(highSurrogateBitPattern - 0xD800) * 0x400
            let lowValue = UInt32(lowSurrogateBitBattern - 0xDC00)
            let unicodeValue = highValue + lowValue + 0x10000
            guard let unicode = Unicode.Scalar(unicodeValue) else {
                throw .couldNotCreateUnicodeScalarFromUInt32(
                    index: self.index, unicodeScalarValue: unicodeValue
                )
            }
            return (unicode, self.index)
        }

        guard let unicode = Unicode.Scalar(bitPattern) else {
            throw .couldNotCreateUnicodeScalarFromUInt32(
                index: self.index, unicodeScalarValue: UInt32(bitPattern)
            )
        }
        return (unicode, self.index)
    }

    @inlinable mutating func parseUnicodeHexSequence() throws(EscapedSequenceError) -> UInt16 {
        // As stated in RFC-8259 an escaped unicode character is 4 HEXDIGITs long
        // https://tools.ietf.org/html/rfc8259#section-7
        guard let (firstHex, startIndex) = read(),
              let (secondHex, _) = read(),
              let (thirdHex, _) = read(),
              let (forthHex, _) = read()
        else {
            throw .jsonError(.unexpectedEndOfFile)
        }

        guard let first = DocumentReader.hexAsciiTo4Bits(firstHex),
              let second = DocumentReader.hexAsciiTo4Bits(secondHex),
              let third = DocumentReader.hexAsciiTo4Bits(thirdHex),
              let forth = DocumentReader.hexAsciiTo4Bits(forthHex)
        else {
            let hexString = String(decoding: [firstHex, secondHex, thirdHex, forthHex], as: Unicode.UTF8.self)
            throw .jsonError(.invalidHexDigitSequence(hexString, index: startIndex))
        }
        let firstByte = UInt16(first) << 4 | UInt16(second)
        let secondByte = UInt16(third) << 4 | UInt16(forth)

        let bitPattern = UInt16(firstByte) << 8 | UInt16(secondByte)

        return bitPattern
    }

    @inlinable static func hexAsciiTo4Bits(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 48 ... 57:
            return ascii - 48
        case 65 ... 70:
            // uppercase letters
            return ascii - 55
        case 97 ... 102:
            // lowercase letters
            return ascii - 87
        default:
            return nil
        }
    }
}
