/// The words each language colors.
struct CodeWords: Sendable {
    let keywords: Set<String>
    /// Keywords that are values: a `/` after them divides.
    let values: Set<String>
    /// Words that are keywords only in some places, and names elsewhere.
    let sometimes: Set<String>
    let types: Set<String>

    private init(_ keywords: String, values: String = "", sometimes: String = "", types: String = "") {
        func set(_ words: String) -> Set<String> { Set(words.split(separator: " ").map(String.init)) }
        self.values = set(values)
        self.sometimes = set(sometimes)
        self.types = set(types)
        self.keywords = set(keywords).union(self.values).union(self.sometimes)
    }

    static func of(_ language: CodeLanguage) -> CodeWords {
        switch language {
        case .json: json
        case .javascript: javascript
        case .typescript, .tsx: typescript
        case .swift: swift
        case .python: python
        case .yaml: yaml
        case .shell: shell
        }
    }

    private static let script = """
        break case catch class const continue debugger default delete do else export extends finally for function \
        if import in instanceof new return switch throw try typeof var void while with yield await
        """
    private static let scriptValues = "false null super this true undefined"
    private static let json = CodeWords("", values: "false null true")
    private static let javascript = CodeWords(
        script, values: scriptValues, sometimes: "as async from get let of set static")
    private static let typescript = CodeWords(
        script + " enum", values: scriptValues,
        sometimes: """
            abstract as async declare from get implements infer interface is keyof let module namespace of \
            override private protected public readonly satisfies set static type
            """,
        types: "any bigint boolean never number object string symbol unknown")
    private static let swift = CodeWords(
        """
        as associatedtype await break case catch class continue default defer deinit do else enum extension \
        fallthrough fileprivate for func guard if import in init inout internal is let operator \
        precedencegroup private protocol public repeat rethrows return static struct subscript switch throw \
        throws try typealias var where while
        """,
        values: "false nil self Self super true",
        sometimes: """
            actor any async borrowing consuming convenience didSet dynamic final get indirect infix isolated lazy \
            macro mutating nonisolated nonmutating open optional override package postfix prefix required \
            sending set some unowned weak willSet
            """)
    private static let python = CodeWords(
        """
        and as assert async await break class continue def del elif else except finally for from global if \
        import in is lambda nonlocal not or pass raise return try while with yield
        """,
        values: "False None True", sometimes: "case match type",
        types: "bool bytes dict float frozenset int list object set str tuple")
    private static let yaml = CodeWords("", values: """
        true True TRUE false False FALSE null Null NULL yes Yes YES no No NO on On ON off Off OFF ~
        """)
    private static let shell = CodeWords(
        """
        case coproc declare do done elif else esac eval exec exit export fi for function if in local readonly \
        return select source then time typeset until while
        """)
}
