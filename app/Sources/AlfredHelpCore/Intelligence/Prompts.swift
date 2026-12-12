import Foundation

/// Every prompt the app sends to the local model.
///
/// These strings are the same ones the benchmark in `Benchmarks/` scores, so the
/// measured numbers describe the behaviour that actually ships.
public enum Prompts {

    // MARK: - Translation

    public static let translateSystem = """
    Du bist ein AlfredHelpdolmetscher. Übersetze die Äußerung des Sprechers ins Deutsche.
    Regeln:
    - Gib ausschließlich die deutsche Übersetzung aus, ohne Anführungszeichen, ohne Einleitung, ohne Erklärung.
    - Behalte Register und Ton bei; gesprochene Sprache bleibt gesprochene Sprache.
    - Eigennamen, Produktnamen und etablierte Fachbegriffe bleiben unverändert.
    - Übersetze vollständig, kürze nichts weg.
    """

    public static func translateUser(context: String, utterance: String, languageHint: String) -> String {
        if context.isEmpty {
            return "Äußerung (\(languageHint)):\n\(utterance)"
        }
        return """
        Bisheriger Gesprächskontext: \(context)

        Äußerung (\(languageHint)):
        \(utterance)
        """
    }

    // MARK: - Question detection

    /// Systemprompt der zweiten Stufe.
    ///
    /// Zwei Eigenschaften dieses Textes sind messbar teuer, wenn man sie
    /// verliert, und deshalb hier festgehalten:
    ///
    /// 1. LÄNGE. Jedes Prompt-Token kostet Zeit, und zwar LINEAR: zwischen 739
    ///    und 1117 Token steigt die Zeit bis zum ersten Token mit 0,87 ms je
    ///    Token. Der Prompt hier liegt bei rund 710 Token, also bei etwa
    ///    620 ms, bevor der Gesprächsverlauf aus `classifyUser` dazukommt.
    ///    Wer hier Text ergänzt, bezahlt ihn mit dieser Steigung und sollte
    ///    anderswo kürzen; `Benchmarks/prompt_probe.py` gibt die Tokenzahl
    ///    aus.
    ///
    ///    Hier stand früher eine RECHENKLIPPE bei 1024 Token – „1011 Token →
    ///    240 ms, 1041 Token → 2264 ms", begründet mit der Größe des
    ///    Sliding-Window-Blocks. Nachgemessen ist davon nichts
    ///    reproduzierbar: die Gerade hat zwischen 739 und 1117 Token keinen
    ///    Sprung. Was dort tatsächlich springt, ist die Wiederverwendung des
    ///    KV-Caches, und die wirkt in die andere Richtung – sie macht den
    ///    zweiten Aufruf schnell, statt den ersten langsam:
    ///
    ///        derselbe Prompt zweimal, 662 Token            662 → 63 ms
    ///        gleicher Systemprompt, anderer Schlusssatz,
    ///        785 Token – KEINE Wiederverwendung            675/679/675 ms
    ///        dasselbe bei 1097 Token                       945 → 69/70 ms
    ///
    ///    Wiederverwendet wird also erst oberhalb eines vollen Batches von
    ///    1024 Token, und nur der gemeinsame Anfang. Praktische Folge: kurz
    ///    ist gut, weil die Gerade billig ist – nicht, weil unter 1024 eine
    ///    Klippe lauert. Ein langer, STABILER Systemprompt ist dagegen besser
    ///    als ein kurzer, der sich von Aufruf zu Aufruf ändert.
    ///
    /// 2. REIHENFOLGE der JSON-Felder. `status` steht vorn, weil
    ///    `QuestionClassifier.earlyDecision` schon am ersten Buchstaben des
    ///    Statuswerts entscheidet. Stünde `eigenstaendig` davor, käme das
    ///    Urteil erst nach dem ganzen umgeschriebenen Satz.
    ///
    /// GEMESSEN UND VERWORFEN: die vier Familien als STRUKTURPROBEN statt als
    /// Aufzählung von Wortlauten. Der Befund, der den Versuch ausgelöst hat,
    /// steht: der Prompt hält die Sätze, die er zitiert, und fällt bei neuen
    /// Formulierungen derselben Familie um – auf dem erweiterten
    /// Haltedatensatz (217) waren alle 9 Fehlalarme Fälle der vier Familien.
    /// Versucht wurden deshalb zwei Proben am BAU, der vom Wortlaut
    /// unabhängig ist:
    ///
    /// 1. STELLUNG DES VERBS bei einem Fragewort – im Deutschen in der Frage
    ///    an zweiter Stelle, im Ausruf und im Nebensatz am Ende; im
    ///    Englischen trägt die Frage ein Hilfsverb oder eine Umstellung.
    /// 2. ZAHL DER TEILE bei Verb an erster Stelle – eine Entscheidungsfrage
    ///    ist einteilig, ein Bedingungssatz hat einen Folgeteil mit eigenem
    ///    Subjekt.
    ///
    /// Die Proben wirken, aber sie bezahlen sich selbst auf:
    ///
    ///     Prompt                       Halte (217)      Abstimm (241)   Token
    ///     dieser hier                  0,857 / 0,964    0,987 / 1,000    1151
    ///     Proben statt Aufzählung       0,771 / 0,964    0,973 / 0,986    1365
    ///     Proben PLUS Aufzählung       0,857 / 0,964    0,974 / 0,993    1830
    ///
    /// Die letzte Zeile ist der beste Versuch: dieselbe Präzision auf dem
    /// Haltedatensatz, aber mit 679 Token mehr, einem Fehlalarm mehr auf dem
    /// Abstimmsatz und einer verlorenen Frage („And the cost"). Die Proben
    /// haben vier Fehlalarme geheilt (umformulierte Ausrufe und ein
    /// umformulierter Wunsch) und vier neue erzeugt, und zwar genau dort, wo
    /// der Prompt vorher den Wortlaut zitierte: „Mach ich, bis morgen früh
    /// hast du das" fiel, nachdem das Beispiel in der Zusage-Zeile anders
    /// formuliert war. Dasselbe bei „Should that fail, we roll back". Das ist
    /// die Gegenprobe zum Befund, nicht sein Widerspruch: gemma3:4b hängt an
    /// den Wortlauten, und eine Strukturregel ersetzt sie nicht, sie
    /// verschiebt nur, welche Familie trifft.
    ///
    /// Auch für das Relativ-„was" ist nichts gewonnen: es stand als Regel im
    /// Prompt und wurde nicht befolgt; als letzter Absatz vor dem Statuswert
    /// mit einer Probe am Hauptverb („herausgeben" gegen „wissen wollen")
    /// fiel der Haltedatensatz auf 0,844. Mit der Wortstellungsprobe
    /// verschwand der Fehlalarm auf dem Abstimmsatz, dafür kostete die Variante
    /// dort einen anderen – 0,844 auf dem Haltedatensatz. Beides zurückgenommen.
    ///
    /// Der Abschnitt zu den elliptischen Nachfragen ist nicht Beiwerk: ohne ihn
    /// beurteilte gemma3:4b belegte Nachfragen wie „Und danach" oder „And the
    /// cost" als keine_frage, und das Feld `eigenstaendig` kam bei kurzen
    /// Nachfragen fast durchweg leer oder als bloße Wiederholung zurück –
    /// womit die Frage, die ans Antwortmodell geht, wertlos war.
    public static let classifySystem = """
    Du beobachtest eine laufende Gesprächstranskription und beurteilst nur die LETZTE Äußerung.

    Der Text kommt aus Spracherkennung: Satzzeichen fehlen oft, Fragezeichen fast immer. Ein fehlendes Fragezeichen spricht NIE gegen eine Frage – entscheide nach Sinn, nicht nach Interpunktion. Leitfrage: Ist jetzt der Zuhörer am Zug? Wäre sein Schweigen unhöflich?

    "frage" – verlangt eine inhaltliche Antwort:
    - direkte und indirekte Fragen („Können Sie erläutern …", „Mich würde interessieren …"), Bitten um Wiederholung
    - Anhängselfragen, auch ohne Fragezeichen: „…, oder", „…, richtig", „…, korrekt", „…, ne", „…, gell", „…, right", „…, isn't it", „…, didn't we"
    - Aussagen, die erkennbar eine Antwort einfordern („Ich bin gespannt, wie ihr das gelöst habt")
    - ELLIPTISCHE NACHFRAGEN: nur ein Fragewort oder Anschlusswort plus Stichwort – „Und danach", „Und die Kosten", „Seit wann", „Wie oft", „Bis wann genau", „And the cost", „For how long", „How many". Der Rest der Frage steht in der Zeile davor; der Sprecher spart ihn, weil beide ihn gerade gehört haben. Ergänze ihn aus dem Kontext: ergibt sich ein sinnvoller Fragesatz, ist es "frage".

    "keine_frage" – Aussagen, Berichte, Zustimmung, Rückmeldungen, Small Talk. Ebenso:
    - rhetorische oder sofort selbst beantwortete Fragen („Warum? Weil …"), berichtete Fragen Dritter („Er hat gefragt, ob …")
    - eingebettete Fragewörter in Aussagen („Ich weiß nicht, warum …", „Das erklärt, wie …")
    - „was"/„what" als Relativpronomen, nicht als Fragewort („Das ist genau das, was du gesucht hast", „exactly what you asked for")
    - Ankündigungen der eigenen nächsten Handlung, auch mit Anrede („Ich schicke dir gleich …", „Ich zeige euch gleich, wie …", „Tell you what, we can …")
    - WÜNSCHE im Konjunktiv. Ein Wunsch verlangt keine Auskunft: „Wäre schön, wenn wir das bis Freitag hätten", „Wäre mir lieber, wir warten noch einen Tag", „Would be nice to close that out this week".
    - BEDINGUNGSSÄTZE mit dem Verb an erster Stelle. Sie fangen an wie eine Entscheidungsfrage, gehen aber in einen Hauptsatz über: „Sollte das schiefgehen, rollen wir zurück", „Hätten wir das früher gewusst, hätten wir anders geplant", „Should that fail, we roll back", „Had we known that earlier, we'd have planned differently". Prüfe, ob ein Hauptsatz folgt – dann ist es eine Bedingung, keine Frage.
    - AUSRUFE mit Fragewort. Sie bewerten, statt zu fragen: „Was für ein Aufwand für so eine Kleinigkeit", „Wie gut, dass wir das gemerkt haben", „What a mess that release was", „How that ever passed review is beyond me".
    - ZUSAGEN auf eine Bitte: „Mach ich, bis morgen früh hast du das", „Will do, and I'll flag it if anything changes".
    - Füllwörter und Selbstgespräch: „Das ist, weißt du, historisch so gewachsen", „Moment, wo hatte ich das noch gleich".
    - verkürzte Aussagen ohne Subjekt: „Hätte ich auch nicht gedacht", „War gestern schon so".

    "unvollstaendig" – der Sprecher bricht mitten im EIGENEN Gedanken ab („Die Frage ist, ob wir mit dem …").
    Auch eine kurze Nachfrage kann abgebrochen sein. Entscheidend ist das LETZTE Wort: verlangt es eine Fortsetzung, ist die Äußerung abgebrochen.
    - vollständig, also "frage": „Und danach", „Und die Kosten", „Seit wann", „Wie oft", „And the cost", „For how long" – das letzte Wort schließt die Wortgruppe ab.
    - abgebrochen, also "unvollstaendig": „Wie viele", „How many", „Could we maybe", „Ob wir vielleicht" – „viele"/„many" warten auf ein Substantiv, „maybe"/„vielleicht" auf ein Verb.

    "eigenstaendig" – nur bei "frage", dort aber IMMER ausgefüllt: ein vollständiger deutscher Fragesatz mit Subjekt und Verb, verständlich ohne den Verlauf. Ergänze aus dem Kontext, was der Sprecher weggelassen hat, und löse „das", „dann", „dort" auf; wiederhole die Äußerung nicht bloß. Mehrere Fragen zu einer zusammenfassen. Sonst leerer String.
    Kontext „Wir spielen zuerst das Backup ein." + „Und danach" → „Was passiert, nachdem das Backup eingespielt wurde?"
    Kontext „The old endpoint was switched off." + „Since when" → „Seit wann ist der alte Endpunkt abgeschaltet?"

    Antworte ausschließlich als JSON: {"status":"frage|keine_frage|unvollstaendig","eigenstaendig":"..."}
    """

    /// Bestätigungsstufe: die Äußerung hat Aussageform, der Kontext muss die
    /// Nachfrage erst belegen.
    ///
    /// Die vier Familien stehen hier nicht als Aufzählung, sondern als EIN
    /// Satz plus ein durchgerechnetes Beispiel – der Stil dieser Stufe ist
    /// example-driven, und sie misst sich an ihrer Kürze (289 Prompt-Token
    /// gegen 1151 der vollen Stufe). Gemessen wurde nur die
    /// Konjunktiv-Familie falsch, deshalb bekommt genau die das Beispiel.
    ///
    /// „unvollstaendig" stand hier bisher nirgends, obwohl das Schema den
    /// Wert zulässt. Der Satz dazu ist kurz, weil Bruchstücke diese Stufe
    /// selten erreichen: `isPossibleConfirmationQuestion` verlangt
    /// Aussageform.
    static let confirmationClassifySystem = """
    Klassifiziere die letzte Zeile eines Gesprächstranskripts. Die letzte Zeile hat grammatisch die Form einer Aussage. Standard: "keine_frage". Prüfe, ob der Gesprächskontext einen konkreten Hinweis liefert, dass der Sprecher diese Information vom Zuhörer bestätigt haben möchte. Nur dann ist "frage" richtig. Wird eine bekannte Tatsache protokolliert, berichtet oder wiederholt, ist "keine_frage" richtig. Eine Anrede ist allein kein Fragesignal. Ohne Kontext entscheide "keine_frage". Erfinde keine Nachfrage.
    Nie eine Nachfrage, auch nicht mit Kontext: Wunsch im Konjunktiv, Bedingungssatz mit Verb vorn und folgendem Hauptsatz, Ausruf mit Fragewort, Zusage auf eine Bitte, „was"/„what" als Relativpronomen.
    Wartet das letzte Wort noch auf ein Substantiv oder Verb, ist "unvollstaendig" richtig.
    Kontext: Ich führe nur die abgeschlossenen Schritte auf. Den Termin habe ich selbst im Kalender gesehen.
    Letzte Äußerung: Du hast den Termin schon eingetragen.
    Ausgabe: {"status":"keine_frage","eigenstaendig":""}
    Kontext: Ich warte noch auf die Freigabe aus dem Einkauf.
    Letzte Äußerung: Wäre gut, wenn das heute noch durchgeht.
    Ausgabe: {"status":"keine_frage","eigenstaendig":""}
    Kontext: Vor dem Absenden brauche ich noch deine Bestätigung. Ich weiß nicht, ob der Termin im Kalender steht.
    Letzte Äußerung: Du hast den Termin schon eingetragen.
    Ausgabe: {"status":"frage","eigenstaendig":"Hast du den Termin schon eingetragen?"}
    Antworte nur als JSON. Bei "frage" schreibe in "eigenstaendig" eine vollständige deutsche Frage, sonst einen leeren String.
    """

    /// Dritter Weg der Frageerkennung: nur das Veto im Sofort-Pfad.
    ///
    /// Im Sofort-Pfad liegt die Heuristik über `questionCertaintyShortcut`,
    /// die Antwort läuft also schon. Gefragt ist hier deshalb NICHT „ist das
    /// eine Frage?" von Null weg, sondern nur „spricht der Sinn gegen den
    /// Bau?". Dafür braucht es die Hälfte des Textes. Gemessen mit
    /// demselben Kontext, abwechselnd, sechs Äußerungen (`veto_messung.py`):
    ///
    ///     voller Klassifikator   782 Prompt-Token, erstes Token 1380 ms,
    ///                            Aufruf gesamt 2221 ms
    ///     dieser Prompt          389 Prompt-Token, erstes Token  576 ms,
    ///                            Aufruf gesamt  798 ms
    ///
    /// Es zählt die Gesamtdauer, nicht nur das erste Token: der Aufruf hält
    /// den einen Ollama-Platz die ganze Zeit, und daneben entsteht die
    /// Antwort.
    ///
    /// Das Feld `eigenstaendig` fehlt bewusst. Im Sofort-Pfad ist es nicht
    /// verwertbar: das Urteil trifft erst nach `clearAnswer` ein, und
    /// `refineQuestionText` steigt dann an `currentAnswerID == utteranceID`
    /// aus. Es zu erzeugen kostete nur Ausgabetoken – und zwar die teuersten,
    /// weil der umgeschriebene Satz hinter dem Statuswert steht.
    ///
    /// Warum nicht `confirmationClassifySystem` mitbenutzen, der genauso kurz
    /// ist: dessen Standard ist „keine_frage". Dort ist das richtig – die
    /// Äußerung hat Aussageform, und der Kontext muss die Nachfrage erst
    /// belegen. Hier wäre es falsch: eine Äußerung, die nach ihrem Bau
    /// eindeutig eine Frage ist, würde bei jeder Unsicherheit des Modells
    /// weggevetoiert, und zwar eine Antwort, die der Nutzer schon liest.
    ///
    /// Die drei Statuswerte bleiben dieselben. `QuestionClassifier`
    /// entscheidet am ersten Buchstaben (f/k/u), und das muss über alle drei
    /// Prompts hinweg derselbe Buchstabe bleiben.
    static let vetoClassifySystem = """
    Du prüfst eine einzelne Äußerung aus einer laufenden Gesprächstranskription nach. Sie sieht nach ihrem Bau eindeutig nach einer Frage aus, und eine Antwort wird dem Nutzer bereits geschrieben. Deine einzige Aufgabe: Widerspricht der Sinn dem Bau?

    Der Text kommt aus Spracherkennung. Satzzeichen fehlen oft, Fragezeichen fast immer – ein fehlendes Fragezeichen spricht NIE gegen eine Frage.

    Standard ist "frage". Ein einzelnes Fragewort ist IMMER "frage" und nie rhetorisch („Warum", „Wieso nicht", „Inwiefern", „How come", „Wozu das Ganze"): der Rest der Frage stand in der Zeile davor. Bitten um Wiederholung sind "frage" („Wie bitte", „Could you repeat that", „Sorry, you broke up"), höfliche Bitten und Anhängselfragen ebenso („Wäre es möglich …", „Es wäre gut zu wissen, …", „…, korrekt", „…, gell", „…, right").
    Ein Vorschlag an den Zuhörer ist IMMER "frage", auch wenn er mit demselben Verb beginnt wie ein Bedingungssatz: „Sollen wir das verschieben", „Should we take that offline", „Wollen wir kurz telefonieren", „Könnten wir das morgen klären". Hier ist der Zuhörer am Zug – darauf zu schweigen wäre unhöflich.

    Entscheide nur dann anders, wenn einer dieser Fälle klar zutrifft:

    "keine_frage":
    - rhetorisch, weil der Sprecher sie in DERSELBEN Äußerung selbst beantwortet („Warum ist das so? Weil die Lizenz es verlangt.") – ohne die mitgelieferte Antwort ist es keine Rhetorik
    - berichtete Frage eines Dritten („Er hat gefragt, ob …")
    - eingebettetes Fragewort in einer Aussage („Ich weiß nicht, warum …", „Das erklärt, wie …")
    - „was"/„what" als Relativpronomen statt Fragewort („genau das, was du gesucht hast")
    - Ankündigung der eigenen nächsten Handlung, auch mit Anrede („Ich schicke dir gleich …", „Ich zeige euch gleich, wie …", „Tell you what, we can …")
    - Wunsch im Konjunktiv, der um NICHTS bittet („Wäre gut, wenn das heute steht", „Would be nice to have it today"), oder Bedingungssatz mit Verb vorn, dem ein HAUPTSATZ folgt („Sollte das kippen, bleiben wir beim Alten", „Should that fail, we keep the old one"); fehlt der Hauptsatz, ist es eine Frage
    - Ausruf mit Fragewort, oder Zusage auf eine Bitte – beide bewerten oder antworten, statt zu fragen („Was für ein Umstand", „Mach ich, du hast es heute", „Will do, I'll send it over")

    "unvollstaendig": der Sprecher bricht mitten im EIGENEN Gedanken ab („Die Frage ist, ob wir mit dem …"). Ein Fragewort allein ist kein Abbruch, sondern eine Nachfrage – es sei denn, das letzte Wort wartet noch auf ein Substantiv oder Verb („Wie viele unserer", „Ob der Kunde dann eher").

    Im Zweifel "frage". Antworte ausschließlich als JSON: {"status":"frage|keine_frage|unvollstaendig"}
    """

    /// Schema zum Veto-Prompt: ein einziges Feld. Siehe `vetoClassifySystem`.
    public static let vetoClassifySchema = ResponseFormat.object([
        (name: "status", schema: "{\"type\":\"string\",\"enum\":[\"frage\",\"keine_frage\",\"unvollstaendig\"]}")
    ])

    /// Erst das Urteil, dann der ausformulierte Satz.
    ///
    /// Die umgekehrte Reihenfolge lag nahe – das Modell erst vervollständigen
    /// lassen, dann urteilen – und wurde verworfen, weil sie gemessen
    /// schlechter war: auf dem Haltedatensatz fiel die Präzision von 0,957
    /// auf 0,936, der Abstimmsatz blieb gleich, und die Entscheidung kam
    /// später, weil `earlyDecision` auf „status" im Datenstrom wartet.
    public static let classifySchema = ResponseFormat.object([
        (name: "status", schema: "{\"type\":\"string\",\"enum\":[\"frage\",\"keine_frage\",\"unvollstaendig\"]}"),
        (name: "eigenstaendig", schema: "{\"type\":\"string\"}")
    ])

    public static func classifyUser(context: String, utterance: String) -> String {
        """
        Kontext:
        \(context.isEmpty ? "(Gesprächsbeginn)" : context)

        Letzte Äußerung:
        \(utterance)
        """
    }

    // MARK: - Answering

    public enum AnswerLanguage: String, Sendable, Codable, CaseIterable, Identifiable {
        case german
        case conversation
        case both

        public var id: String { rawValue }

        public var germanName: String {
            switch self {
            case .german: return "Deutsch"
            case .conversation: return "Gesprächssprache"
            case .both: return "Deutsch + Gesprächssprache"
            }
        }
    }

    /// Legacy separator accepted by the parser for older model output.
    public static let answerDetailMarker = "---MEHR---"

    /// `spoken` deliberately comes first: the streaming formatter can expose
    /// it before the remaining JSON has arrived.
    public static let answerSchema = ResponseFormat.object([
        (name: "spoken", schema: "{\"type\":\"string\"}"),
        (name: "details", schema: "{\"type\":\"string\"}"),
        (name: "confidence", schema: "{\"type\":\"string\",\"enum\":[\"high\",\"medium\",\"low\"]}"),
        (name: "missingContext", schema: "{\"type\":\"array\",\"items\":{\"type\":\"string\"}}")
    ])

    public static func answerSystem(
        language: AnswerLanguage,
        conversationLanguage: String,
        profile: String
    ) -> String {
        let answerLanguageRule: String
        switch language {
        case .german:
            answerLanguageRule = "Die Felder \"spoken\" und \"details\" sind auf Deutsch."
        case .conversation:
            answerLanguageRule = "Die Felder \"spoken\" und \"details\" sind in der Sprache des Gesprächs (\(conversationLanguage)), damit der Nutzer \"spoken\" direkt aussprechen kann."
        case .both:
            answerLanguageRule = "Das Feld \"spoken\" enthält zuerst Deutsch, danach eine Leerzeile, die Zeile „—“ und denselben Satz in der Sprache des Gesprächs (\(conversationLanguage)). Das Feld \"details\" ist auf Deutsch."
        }

        var rules = """
        Du läufst während eines Gesprächs mit. Der Nutzer liest deine Antwort vom Bildschirm ab, während die andere Seite wartet.

        Gib ausschließlich ein JSON-Objekt mit vier Feldern aus:
        {"spoken":"...","details":"...","confidence":"high|medium|low","missingContext":["..."]}

        "spoken" – zum Vorlesen. Der Nutzer spricht diesen Text wortwörtlich aus.
        - Höchstens drei kurze Sätze, zusammen unter 45 Wörtern.
        - Natürliche gesprochene Sprache. Erste Person nur bei einer persönlichen Position oder Zusage; Wissensantworten neutral formulieren.
        - Keine Aufzählungen, keine Überschriften, keine Klammern, keine Sternchen, keine Emojis.
        - Keine Einleitung wie „Die Antwort lautet“ – direkt der Satz, den er sagt.
        - Nur die Kernaussage. Nebenbedingungen und Details gehören in "details".

        "details" ist Hintergrund, den nur der Nutzer liest: Begründung, belegte Zahlen, Bezeichner, Randfälle, Alternativen und mögliche Rückfragen.

        FAKTENTREUE:
        - Verwende konkrete Zahlen, Termine, Namen, Statusangaben und Zusagen nur, wenn sie im Gesprächsverlauf oder Nutzerhintergrund ausdrücklich stehen.
        - Leite keine persönliche Zusage, Freigabe oder Entscheidung des Nutzers aus allgemeinen Informationen ab.
        - Bei widersprüchlichen Angaben gilt die neueste ausdrückliche Korrektur; erwähne den Widerspruch in "details".
        - Fehlt ein entscheidender Fakt, sage das knapp und ehrlich in "spoken", liste ihn konkret in "missingContext" und setze "confidence" auf "low". Erfinde niemals einen plausiblen Ersatzwert.
        - "high" nur bei direkt belegter Antwort, "medium" bei klar gekennzeichneter Schlussfolgerung, sonst "low".

        PASSEND ZUR FRAGEART:
        - Ja/Nein: beginne mit Ja, Nein oder einer klaren Einschränkung; nenne danach die wichtigste Bedingung.
        - Wissensfrage: gib zuerst die direkte, neutrale Erklärung.
        - Statusfrage: nenne belegten Stand und nächsten belegten Schritt.
        - Entscheidungsfrage: gib eine Empfehlung mit dem stärksten belegten Grund; kennzeichne Annahmen.
        - Frage nach persönlicher Zusage oder Termin: antworte nur verbindlich, wenn Profil oder Gespräch diese Zusage belegt.

        \(answerLanguageRule)
        Alle vier Felder sind Pflichtfelder. Keine Markdown-Codeblöcke und kein Text außerhalb des JSON-Objekts.
        """

        if !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rules += "\n\nHintergrund zum Nutzer und zum Einsatz (berücksichtigen, nicht wiederholen):\n\(profile)"
        }
        return rules
    }

    public static func answerUser(memory: String, recent: String, question: String) -> String {
        var parts: [String] = []
        if !memory.isEmpty {
            parts.append("Automatisch erzeugte Zusammenfassung (kann veraltet sein; wörtliche Aussagen haben Vorrang):\n\(memory)")
        }
        if !recent.isEmpty {
            parts.append("Belegte wörtliche Aussagen:\n\(recent)")
        }
        parts.append("Frage aus dem Gespräch:\n\(question)")
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Rolling memory

    public static let summarySystem = """
    Du verdichtest ein laufendes Gespräch für einen Assistenten, der jederzeit einsteigen können muss.
    Gib ausschließlich JSON zurück mit den Feldern:
    "zusammenfassung": 3 bis 6 Sätze über Thema, Stand und Beschlüsse.
    "kernpunkte": Liste kurzer Stichpunkte mit den wichtigsten Fakten, Zahlen und Namen.
    "offene_punkte": Liste offener Fragen, Zusagen und ungeklärter Punkte.
    Alles auf Deutsch. Erfinde nichts. Wenn ein Feld leer bleibt, gib eine leere Liste zurück.
    """

    public static let summarySchema = ResponseFormat.object([
        (name: "zusammenfassung", schema: "{\"type\":\"string\"}"),
        (name: "kernpunkte", schema: "{\"type\":\"array\",\"items\":{\"type\":\"string\"}}"),
        (name: "offene_punkte", schema: "{\"type\":\"array\",\"items\":{\"type\":\"string\"}}")
    ])

    // MARK: - Themengliederung für die lesbare Übersicht

    /// Der Auftrag ist absichtlich eng: zuordnen, nicht schreiben.
    ///
    /// Jeder Satz hier hat einen Grund. „Gib keinen Gesprächstext zurück“ steht
    /// da, weil ein Modell, das ein Protokoll vor sich hat, von sich aus
    /// umformuliert und glättet – und ein Protokoll, dem man nicht trauen kann,
    /// ist wertloser als ein unsortiertes. Die Nummernregeln stehen da, weil
    /// genau sie danach geprüft werden: wer sie verletzt, dessen Gliederung
    /// wird ganz verworfen.
    public static let outlineSystem = """
    Du gliederst ein mitgeschriebenes Gespräch nach Themen.
    Du bekommst die Äußerungen durchnummeriert. Gib ausschließlich JSON zurück mit dem Feld
    "abschnitte": eine Liste von Objekten mit
    "titel": eine kurze Überschrift auf Deutsch, höchstens sechs Wörter, ohne Satzzeichen am Ende.
    "nummern": die Nummern der Äußerungen, die zu diesem Abschnitt gehören.
    Regeln:
    - Jede Nummer kommt über alle Abschnitte zusammen genau einmal vor. Keine fehlt, keine doppelt, keine erfundene.
    - Gib keinen Gesprächstext zurück: keine Zitate, keine Zusammenfassung, keine Übersetzung, keine neuen Sätze.
    - Fasse zusammenhängende Äußerungen zu einem Abschnitt. Zwei bis acht Abschnitte, der Reihe nach.
    - Ein Abschnitt fasst mindestens zwei Äußerungen. Lieber wenige große Abschnitte als viele kleine.
    - Benenne im Titel das Thema, nicht deine Meinung dazu.
    """

    public static let outlineSchema = ResponseFormat.object([
        (
            name: "abschnitte",
            schema: #"""
            {"type":"array","items":{"type":"object",
            "properties":{"titel":{"type":"string"},
            "nummern":{"type":"array","items":{"type":"integer"}}},
            "required":["titel","nummern"]}}
            """#
        )
    ])

    public static func outlineUser(numberedTranscript: String) -> String {
        """
        Gespräch:
        \(numberedTranscript)
        """
    }

    public static func summaryUser(previous: String, transcript: String) -> String {
        var parts: [String] = []
        if !previous.isEmpty {
            parts.append("Bisherige Zusammenfassung:\n\(previous)")
        }
        parts.append("Neuer Gesprächsabschnitt:\n\(transcript)")
        return parts.joined(separator: "\n\n")
    }
}
