/++
Parser for ClickHouse type names such as `Nullable(String)`,
`DateTime64(3, 'UTC')`, `Enum8('a' = 1, 'b' = 2)` or
`Tuple(id UInt64, name String)`.

The server sends the type of every column as a string; the parser turns it
into a `TypeNode` tree that the column factory works from.

Internal: this module is not part of the stable API and may change in any
release.

Copyright: Copyright © 2026, Vadim Lopatin
License:   $(LINK2 https://www.boost.org/LICENSE_1_0.txt, Boost License 1.0).
+/
module clickhoused.types.parser;

import std.ascii : isDigit;

import clickhoused.exception : ProtocolException;

/// A parsed type: a name with optional arguments, e.g. `FixedString(16)`.
struct TypeNode
{
    /// Type name, e.g. `"FixedString"`.
    string name;
    /// Arguments in parentheses; empty if the type has none.
    TypeArg[] args;

    /// Formats the type back into ClickHouse syntax.
    string toString() const @safe pure
    {
        if (args.length == 0)
            return name;
        string s = name ~ "(";
        foreach (i, ref arg; args)
        {
            if (i)
                s ~= ", ";
            s ~= arg.toString();
        }
        return s ~ ")";
    }
}

/// Kind of a `TypeArg`.
enum TypeArgKind
{
    /// A nested type, e.g. `String` in `Nullable(String)`.
    type,
    /// An integer, e.g. `16` in `FixedString(16)`.
    number,
    /// A quoted string, e.g. `'UTC'` in `DateTime('UTC')`.
    text,
    /// An enum element, e.g. `'a' = 1` in `Enum8('a' = 1)`.
    enumValue,
    /// A named element, e.g. `id UInt64` in `Tuple(id UInt64)`.
    namedType,
    /// A named number, e.g. `max_types=2` in `Dynamic(max_types=2)`.
    parameter,
    /++
    The arguments of a `JSON` type as written, e.g.
    ``max_dynamic_paths=10, `a.b` UInt32, SKIP `x.y` ``: they are kept as text,
    since the client receives JSON values as text.
    +/
    raw,
}

/// One argument of a `TypeNode`.
struct TypeArg
{
    /// Which fields below are meaningful.
    TypeArgKind kind;
    /// Nested type, for `TypeArgKind.type` and `TypeArgKind.namedType`.
    TypeNode type;
    /// Value, for `TypeArgKind.number`, `TypeArgKind.enumValue` and `TypeArgKind.parameter`.
    long number;
    /// String, for `TypeArgKind.text`; label, for `TypeArgKind.enumValue`;
    /// element name, for `TypeArgKind.namedType`; name, for `TypeArgKind.parameter`;
    /// the arguments' text, for `TypeArgKind.raw`.
    string text;

    /// Formats the argument back into ClickHouse syntax.
    string toString() const @safe pure
    {
        import std.conv : to;

        final switch (kind)
        {
        case TypeArgKind.type:
            return type.toString();
        case TypeArgKind.number:
            return number.to!string;
        case TypeArgKind.text:
            return quote(text);
        case TypeArgKind.enumValue:
            return quote(text) ~ " = " ~ number.to!string;
        case TypeArgKind.namedType:
            return quoteName(text) ~ " " ~ type.toString();
        case TypeArgKind.parameter:
            return text ~ "=" ~ number.to!string;
        case TypeArgKind.raw:
            return text;
        }
    }
}

/// An element name as written in a type: in backquotes unless it is a plain identifier.
private string quoteName(string name) @safe pure
{
    bool plain = name.length != 0 && !(name[0] >= '0' && name[0] <= '9');
    foreach (c; name)
        if (!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_'))
            plain = false;
    if (plain)
        return name;
    string s = "`";
    foreach (char c; name)
    {
        if (c == '`' || c == '\\')
            s ~= '\\';
        s ~= c;
    }
    return s ~ "`";
}

/++
Deepest nesting of types the parser accepts, e.g. `Array(Array(...))`. It keeps
the parser, and the column factory that recurses along, from overflowing the
stack (a fiber's in particular); real types stay far below it.
+/
enum size_t maxTypeDepth = 100;

/++
Parses a ClickHouse type name.

Throws: `ProtocolException` if `typeName` is not a valid type name or is
nested more than `maxTypeDepth` levels deep.
+/
TypeNode parseType(string typeName) @safe pure
{
    auto p = Parser(typeName);
    auto node = p.parseNode();
    p.skipSpaces();
    if (p.pos != typeName.length)
        p.fail("unexpected characters after the type");
    return node;
}

///
@safe pure unittest
{
    auto t = parseType("Nullable(FixedString(16))");
    assert(t.name == "Nullable");
    assert(t.args[0].type.name == "FixedString");
    assert(t.args[0].type.args[0].number == 16);

    auto e = parseType("Enum8('increment' = 1, 'gauge' = 2)");
    assert(e.args[1].kind == TypeArgKind.enumValue);
    assert(e.args[1].text == "gauge" && e.args[1].number == 2);

    assert(parseType("DateTime('Europe/Lisbon')").args[0].text == "Europe/Lisbon");
}

@safe pure unittest
{
    import std.exception : assertThrown;

    // Round trips
    foreach (s; [
        "UInt64", "Array(Nullable(String))", "DateTime64(3, 'UTC')",
        "Tuple(id UInt64, name String)", "Map(String, Array(Tuple(UInt8, Float64)))",
        "Decimal(18, 4)", "Enum16('a' = -1, 'b\\'c' = 300)", "Dynamic(max_types=2)",
    ])
        assert(parseType(s).toString() == s, s);

    // JSON arguments are kept as text
    enum json = "JSON(max_dynamic_paths=10, `a.b` UInt32, `c)d` Array(String), SKIP `x.y`, SKIP REGEXP 'z.*)')";
    assert(parseType(json).args.length == 1 && parseType(json).args[0].kind == TypeArgKind.raw);
    assert(parseType(json).toString() == json && parseType("JSON").args.length == 0);
    assert(parseType("Array(JSON( ))").toString() == "Array(JSON)");
    assertThrown!ProtocolException(parseType("JSON(a UInt8"));

    const dynamic = parseType("Dynamic(max_types = 10)");
    assert(dynamic.args[0].kind == TypeArgKind.parameter && dynamic.args[0].text == "max_types"
            && dynamic.args[0].number == 10 && dynamic.toString() == "Dynamic(max_types=10)");

    // Spacing is irrelevant; backquoted element names are accepted
    assert(parseType(" Tuple( `my field` UInt8 ,x String ) ").toString() == "Tuple(`my field` UInt8, x String)");
    assert(parseType("Tuple(\n    a UInt8,\n    `1` String)").toString() == "Tuple(a UInt8, `1` String)");

    foreach (bad; [
        "", "(", "Nullable(", "Nullable(String", "Enum8('a' = )", "UInt8)", "1abc", "A('x"
    ])
        assertThrown!ProtocolException(parseType(bad), bad);

    // Nesting is limited: deeper input is refused, not followed into a stack overflow
    import std.array : replicate;

    enum depth = maxTypeDepth - 1;
    assert(parseType("Array(".replicate(depth) ~ "UInt8" ~ ")".replicate(depth)).name == "Array");
    assertThrown!ProtocolException(parseType("Array(".replicate(50_000) ~ "UInt8" ~ ")".replicate(50_000)));
    assertThrown!ProtocolException(parseType("Tuple(a ".replicate(maxTypeDepth) ~ "UInt8" ~ ")".replicate(
            maxTypeDepth)));
}

private string quote(string s) @safe pure
{
    string r = "'";
    foreach (char c; s)
    {
        if (c == '\'' || c == '\\')
            r ~= '\\';
        r ~= c;
    }
    return r ~ "'";
}

private struct Parser
{
    string input;
    size_t pos;
    size_t nesting; // of parseNode calls

    TypeNode parseNode() @safe pure
    {
        if (++nesting > maxTypeDepth)
            fail("types nested too deeply");
        scope (exit)
            nesting--;
        skipSpaces();
        TypeNode node;
        node.name = parseIdentifier();
        skipSpaces();
        if (peek == '(' && node.name == "JSON")
        {
            // Typed paths, SKIP clauses and parameters: kept as text
            pos++;
            const raw = parseRawArguments();
            if (raw.length)
                node.args ~= TypeArg(TypeArgKind.raw, TypeNode.init, 0, raw);
        }
        else if (peek == '(')
        {
            pos++;
            skipSpaces();
            if (peek != ')')
            {
                for (;;)
                {
                    node.args ~= parseArg();
                    skipSpaces();
                    if (peek == ',')
                    {
                        pos++;
                        continue;
                    }
                    break;
                }
            }
            expect(')');
        }
        return node;
    }

    TypeArg parseArg() @safe pure
    {
        skipSpaces();
        TypeArg arg;
        const c = peek;
        if (c == '\'')
        {
            arg.text = parseQuoted();
            skipSpaces();
            if (peek == '=')
            {
                pos++;
                skipSpaces();
                arg.kind = TypeArgKind.enumValue;
                arg.number = parseNumber();
            }
            else
                arg.kind = TypeArgKind.text;
        }
        else if (c == '-' || isDigit(c))
        {
            arg.kind = TypeArgKind.number;
            arg.number = parseNumber();
        }
        else if (c == '`')
        {
            arg.kind = TypeArgKind.namedType;
            arg.text = parseBackquoted();
            arg.type = parseNode();
        }
        else
        {
            // A type, "name Type" (a named tuple element) or "name=number" (a parameter)
            const start = pos;
            const ident = parseIdentifier();
            skipSpaces();
            if (peek == '=')
            {
                pos++;
                skipSpaces();
                arg.kind = TypeArgKind.parameter;
                arg.text = ident;
                arg.number = parseNumber();
            }
            else if (isIdentStart(peek))
            {
                arg.kind = TypeArgKind.namedType;
                arg.text = ident;
                arg.type = parseNode();
            }
            else
            {
                pos = start;
                arg.kind = TypeArgKind.type;
                arg.type = parseNode();
            }
        }
        return arg;
    }

    /// The text up to the `)` that closes the current argument list (consumed), skipping quoted text and
    /// nested parentheses; trimmed.
    string parseRawArguments() @safe pure
    {
        import std.string : strip;

        const start = pos;
        size_t depth;
        while (pos < input.length)
        {
            const c = input[pos];
            if (c == '\'' || c == '`')
            {
                parseDelimited(c);
                continue;
            }
            if (c == '(')
                depth++;
            else if (c == ')')
            {
                if (depth == 0)
                {
                    const text = input[start .. pos].strip;
                    pos++;
                    return text;
                }
                depth--;
            }
            pos++;
        }
        fail("expected ')'");
        assert(0);
    }

    string parseIdentifier() @safe pure
    {
        const start = pos;
        if (!isIdentStart(peek))
            fail("expected a type name");
        while (pos < input.length && isIdentChar(input[pos]))
            pos++;
        return input[start .. pos];
    }

    long parseNumber() @safe pure
    {
        import std.conv : ConvException, to;

        const start = pos;
        if (peek == '-')
            pos++;
        if (!isDigit(peek))
            fail("expected a number");
        while (pos < input.length && isDigit(input[pos]))
            pos++;
        try
            return input[start .. pos].to!long;
        catch (ConvException)
            fail("number out of range");
        assert(0);
    }

    string parseQuoted() @safe pure
    {
        return parseDelimited('\'');
    }

    string parseBackquoted() @safe pure
    {
        return parseDelimited('`');
    }

    string parseDelimited(char quoteChar) @safe pure
    {
        expect(quoteChar);
        string s;
        for (;;)
        {
            if (pos >= input.length)
                fail("unterminated quoted string");
            const c = input[pos++];
            if (c == '\\')
            {
                if (pos >= input.length)
                    fail("unterminated quoted string");
                s ~= input[pos++];
            }
            else if (c == quoteChar)
            {
                if (peek == quoteChar) // doubled quote
                {
                    s ~= quoteChar;
                    pos++;
                }
                else
                    return s;
            }
            else
                s ~= c;
        }
    }

    void expect(char c) @safe pure
    {
        skipSpaces();
        if (peek != c)
            fail("expected '" ~ c ~ "'");
        pos++;
    }

    void skipSpaces() @safe pure nothrow @nogc
    {
        while (pos < input.length && (input[pos] == ' ' || input[pos] == '\t' || input[pos] == '\n'))
            pos++;
    }

    @property char peek() const @safe pure nothrow @nogc
    {
        return pos < input.length ? input[pos] : '\0';
    }

    noreturn fail(string what) const @safe pure
    {
        import std.conv : to;

        throw new ProtocolException("Invalid type name '" ~ input ~ "' at position " ~ pos.to!string ~ ": " ~ what);
    }
}

private bool isIdentStart(char c) @safe pure nothrow @nogc
{
    import std.ascii : isAlpha;

    return isAlpha(c) || c == '_';
}

private bool isIdentChar(char c) @safe pure nothrow @nogc
{
    import std.ascii : isAlphaNum;

    return isAlphaNum(c) || c == '_';
}
