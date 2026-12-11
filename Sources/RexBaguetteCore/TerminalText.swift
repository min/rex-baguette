/// Escape only dynamic text, before inserting it into terminal control sequences.
public enum TerminalText {
    public static func singleLine(text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0...31, 127...159: result.append(" ")
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    public static func streamingTitle(name: String) -> String {
        let title = singleLine(text: name)
        // Rex separates OSC 7501 fields with semicolons.
        let field = String(title.unicodeScalars.map { $0 == ";" ? "；" : Character($0) })
        return "\u{1B}]2;Sim: \(title)\u{07}"
            + "\u{1B}]7501;state=working;app=baguette;msg=Streaming \(field)\u{07}"
    }
}
