extension JSONParser {
    /// For a document that is an object, or an array whose elements are objects, the members of each object named in
    /// `names` whose values are strings: each string's UTF-8 bytes, with its escapes resolved, keyed by member name.
    ///
    /// The document is read once and checked as `parse(bytes:)` checks it. A string is read straight into its bytes,
    /// with no `String` made for it. As with `parse(bytes:)`, the last of members with the same name wins, and a named
    /// member whose last value is not a string is left out. An array element that is not an object gives an empty
    /// entry, so that entries line up with elements.
    public func stringMembers(named names: [String], in bytes: [UInt8]) throws(JSONError) -> [[String: [UInt8]]] {
        var impl = JSONParserImpl(bytes: bytes)
        return try impl.stringMembers(named: names)
    }
}

extension JSONParserImpl {
    mutating func stringMembers(named names: [String]) throws(JSONError) -> [[String: [UInt8]]] {
        var objects: [[String: [UInt8]]] = []
        guard let (first, firstIndex) = readNonWhitespace() else {
            throw .unexpectedEndOfFile
        }

        switch first {
        case UInt8(ascii: "{"):
            objects.append(try stringMembersOfObject(named: names))

        case UInt8(ascii: "["):
            depth += 1
            defer { depth -= 1 }
            if peekNonWhitespace() == UInt8(ascii: "]") {
                _ = reader.read()
                break
            }

            while true {
                var separator: (UInt8, Int)?
                if peekNonWhitespace() == UInt8(ascii: "{") {
                    _ = reader.read()
                    objects.append(try stringMembersOfObject(named: names))
                    separator = readNonWhitespace()
                } else {
                    objects.append([:])
                    separator = try separatorAfter(try parseValue())
                }

                guard let (byte, index) = separator else {
                    throw .unexpectedEndOfFile
                }

                if byte == UInt8(ascii: "]") {
                    break
                }

                guard byte == UInt8(ascii: ",") else {
                    throw .unexpectedCharacter(ascii: byte, characterIndex: index)
                }
            }

        default:
            throw .unexpectedCharacter(ascii: first, characterIndex: firstIndex)
        }

        if let (byte, index) = readNonWhitespace() {
            throw .unexpectedCharacter(ascii: byte, characterIndex: index)
        }

        return objects
    }

    /// The named string members of the object whose `{` was read last.
    mutating func stringMembersOfObject(named names: [String]) throws(JSONError) -> [String: [UInt8]] {
        guard depth < 512 else {
            throw .tooManyNestedArraysOrDictionaries(characterIndex: reader.index)
        }

        depth += 1
        defer { depth -= 1 }
        var members: [String: [UInt8]] = [:]
        guard var (byte, index) = readNonWhitespace() else {
            throw .unexpectedEndOfFile
        }

        if byte == UInt8(ascii: "}") {
            return members
        }

        while true {
            guard byte == UInt8(ascii: "\"") else {
                throw .unexpectedCharacter(ascii: byte, characterIndex: index)
            }

            let key = try parseString()
            guard let (colon, colonIndex) = readNonWhitespace() else {
                throw .unexpectedEndOfFile
            }

            guard colon == UInt8(ascii: ":") else {
                throw .unexpectedCharacter(ascii: colon, characterIndex: colonIndex)
            }

            var separator: (UInt8, Int)?
            if names.contains(key) && peekNonWhitespace() == UInt8(ascii: "\"") {
                _ = reader.read()
                var string: [UInt8] = []
                try reader.readUnescapedBytesTillNextUnescapedQuote(into: &string)
                members[key] = string
                separator = readNonWhitespace()
            } else {
                members[key] = nil
                separator = try separatorAfter(try parseValue())
            }

            guard let (separatorByte, separatorIndex) = separator else {
                throw .unexpectedEndOfFile
            }

            if separatorByte == UInt8(ascii: "}") {
                return members
            }

            guard separatorByte == UInt8(ascii: ",") else {
                throw .unexpectedCharacter(ascii: separatorByte, characterIndex: separatorIndex)
            }

            guard let next = readNonWhitespace() else {
                throw .unexpectedEndOfFile
            }

            (byte, index) = next
        }
    }

    /// The first byte after `value` that is not whitespace. A number is only known to end at the byte after it, which
    /// `parseValue()` has already read.
    mutating func separatorAfter(_ value: JSONValue) throws(JSONError) -> (UInt8, Int)? {
        guard case .number = value else {
            return readNonWhitespace()
        }

        guard let byte = reader.value else {
            throw .unexpectedEndOfFile
        }

        switch byte {
        case UInt8(ascii: " "), UInt8(ascii: "\r"), UInt8(ascii: "\n"), UInt8(ascii: "\t"):
            return readNonWhitespace()
        default:
            return (byte, reader.index)
        }
    }

    /// Reads past whitespace, and returns the next byte and its index; nil at the end of the document.
    mutating func readNonWhitespace() -> (UInt8, Int)? {
        while let (byte, index) = reader.read() {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\r"), UInt8(ascii: "\n"), UInt8(ascii: "\t"):
                continue
            default:
                return (byte, index)
            }
        }

        return nil
    }

    /// Reads past whitespace, and returns the next byte without reading it; nil at the end of the document.
    mutating func peekNonWhitespace() -> UInt8? {
        while reader.index + 1 < reader.count {
            let byte = reader.array[reader.index + 1]
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\r"), UInt8(ascii: "\n"), UInt8(ascii: "\t"):
                _ = reader.read()
            default:
                return byte
            }
        }

        return nil
    }
}

extension DocumentReader {
    /// Appends the string whose opening quote was read last to `output`, as UTF-8 with its escapes resolved.
    @usableFromInline mutating func readUnescapedBytesTillNextUnescapedQuote(into output: inout [UInt8]) throws(JSONError) {
        var segmentStart = self.index + 1
        var position = segmentStart
        while true {
            position = indexOfQuoteBackslashOrControlCharacter(from: position)
            guard position < self.count else {
                break
            }

            let byte = self.array[position]
            if byte == UInt8(ascii: "\"") {
                output.append(contentsOf: self.array[segmentStart..<position])
                self.index = position
                self.value = byte
                return
            }

            output.append(contentsOf: self.array[segmentStart..<position])
            self.index = position
            self.value = byte
            guard byte == UInt8(ascii: "\\") else {
                output.append(byte)
                throw .unescapedControlCharacterInString(
                    ascii: byte, in: String(decoding: output, as: Unicode.UTF8.self), index: position)
            }

            if position + 1 < self.count, let escaped = Self.singleByteEscape(self.array[position + 1]) {
                output.append(escaped)
                position += 2
                segmentStart = position
                continue
            }

            do throws(EscapedSequenceError) {
                let (escaped, newIndex) = try parseEscapeSequence()
                output.append(contentsOf: escaped.utf8)
                position = newIndex + 1
                segmentStart = position
            } catch {
                // At the end of the document `self.index` is past the last byte.
                output.append(contentsOf: self.array[position..<min(self.index + 1, self.array.count)])
                let string = String(decoding: output, as: Unicode.UTF8.self)
                switch error {
                case let .unexpectedEscapedCharacter(ascii, failureIndex):
                    throw .unexpectedEscapedCharacter(ascii: ascii, in: string, index: failureIndex)
                case let .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(failureIndex):
                    throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(in: string, index: failureIndex)
                case let .couldNotCreateUnicodeScalarFromUInt32(failureIndex, unicodeScalarValue):
                    throw .couldNotCreateUnicodeScalarFromUInt32(
                        in: string, index: failureIndex, unicodeScalarValue: unicodeScalarValue)
                case let .jsonError(jsonError):
                    throw jsonError
                }
            }
        }

        self.index = self.array.endIndex
        self.value = nil
        throw .unexpectedEndOfFile
    }

    /// The index of the first quote, backslash or control character at or after `start`; `count` when there is none.
    @usableFromInline func indexOfQuoteBackslashOrControlCharacter(from start: Int) -> Int {
        self.array.withUnsafeBufferPointer { buffer in
            var position = start
            while position < buffer.count {
                let byte = buffer[position]
                if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") || byte < 0x20 {
                    return position
                }

                position += 1
            }

            return buffer.count
        }
    }

    /// The byte an escape stands for, given the character after its backslash; nil for `\u` and for characters that
    /// are no escape.
    @usableFromInline static func singleByteEscape(_ character: UInt8) -> UInt8? {
        switch character {
        case UInt8(ascii: "\""): UInt8(ascii: "\"")
        case UInt8(ascii: "\\"): UInt8(ascii: "\\")
        case UInt8(ascii: "/"): UInt8(ascii: "/")
        case UInt8(ascii: "b"): 0x08
        case UInt8(ascii: "f"): 0x0C
        case UInt8(ascii: "n"): 0x0A
        case UInt8(ascii: "r"): 0x0D
        case UInt8(ascii: "t"): 0x09
        default: nil
        }
    }
}
