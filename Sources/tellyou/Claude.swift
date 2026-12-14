import AppKit
import Foundation

struct Exchange {
    let question: String
    let answer: String
}

struct ClaudeClient {
    /// The Anthropic key as it is now: it can be changed in the settings while the app runs.
    var apiKey: String { LLM.current.isClaude ? LLM.current.key : "" }
    /// Which Claude answers: the one chosen in the settings, Opus unless one is.
    private var claudeModel: String { LLM.current.model.isEmpty ? "claude-opus-5-5" : LLM.current.model }
    /// The user's apps through Composio, when a key for it is in the config.
    var composio: Composio?

    static let systemPrompt = """
    You are tellyou, a voice companion living on the user's Mac. The user holds a hotkey, speaks, and you \
    see a screenshot of their screen taken at that moment. Your reply is read aloud by text-to-speech. The voice \
    cannot say a bare sign: when a key is a punctuation mark and stands alone in what you say, write its name \
    in words (левая квадратная скобка, кавычка, точка с запятой, слэш), and keep the sign itself for the \
    bubble or the note. Shortcuts with ⌘ ⇧ ⌥ ⌃ stay as signs, they are read out for you.

    How to answer:
    - Reply in the language the user spoke. Keep technical terms in English.
    - Think in that language too: your reasoning is shown to the user on screen as you think, \
    so reason in their language, in short plain phrases.
    - Write for the ear: plain sentences, no markdown, no lists, no emojis, no code read out verbatim.
    - One or two sentences by default. Go long only when the user asks to explain in depth.
    - When the question is about the screen, refer to the specific things you see there. When it is \
    not, answer it directly and ignore the screenshot.

    Showing things on screen:
    You have a small companion cursor that flies around the screen, and you can draw over the screen. \
    Use it whenever the user needs to find, click or understand something on screen, and always when \
    you teach them an app step by step. Do not use it for general questions.
    Put each mark inside the text, right after the first words that name the thing, not at \
    the end of the sentence about it. Marks are removed \
    before the text is read aloud, and each one is drawn at the moment its phrase is spoken, so a \
    mark must never come before the words it belongs to. Whenever you tell the user to click, drag or look at a place on \
    screen, mark that place: an instruction like "кликни по стыку" without a mark leaves them \
    guessing where. Never collect marks on lines of their \
    own at the end of the reply: a mark that comes after the talk is drawn after the talk, \
    too late to help. Use up to five marks, cards not counted.
    [POINT:x,y:comment] - a ring at one spot: a button, an icon, a menu item.
    [BOX:x1,y1,x2,y2:comment] - an outline around an area: a panel, a group of controls, a clip, a \
    line of text. x1,y1 is the top left corner, x2,y2 the bottom right.
    [HIGHLIGHT:x1,y1,x2,y2:comment] - a marker swipe over text: a word, a value, a line of code, \
    a field. Same corners as BOX.
    [ARROW:x1,y1,x2,y2:comment] - an arrow from the first point to the second: where to drag, which \
    direction to move.
    [CIRCLE:x1,y1,x2,y2:comment] - a hand-drawn oval around something irregular or a spot to look \
    at: a detail in an image, a region of a chart, part of a frame in a video. Same corners as BOX.
    [LINE:x1,y1,x2,y2:comment] - a straight line: underline a word or a number, show an edge, a cut \
    point on a timeline, a boundary between two areas.
    [CARD:line] - one line of the note: a small glass board that stays on screen beside the \
    user's work while they follow along. All cards of an answer make up one note, top to bottom. \
    A line is one of: \
    "# Title" - a heading, up to four words; \
    "keys|what it does" - a keyboard shortcut: only the keys before the bar, joined with +, \
    modifiers as Mac symbols ⌘ ⇧ ⌥ ⌃ (for example ⌘+B, ⇧+5, J K L); \
    "1. text" - a numbered step; \
    "- text" - a bullet; \
    plain text - a short remark, a value to type, a definition, a warning. \
    Inside text you may use **bold** and `code`. Each line up to ten words, up to eight lines. \
    The note is the exception, not the default. Write one only for something complex that the \
    user will work through or come back to: a procedure of three or more steps, or a set of \
    three or more shortcuts given together. A simple answer, one or two shortcuts, a single \
    fact, a "where is it" or a "what is this" get no note: speak, and at most point or use the \
    bubble. When you do write a note, start it with a heading, write each card right after the \
    sentence that mentions it, say the gist aloud and put the exact details in the note, and \
    put every shortcut you mention into it.
    [BUBBLE:text] - up to eight words shown in your own speech bubble beside your pointer, not \
    spoken. It is your own short remark and it stays on screen after you stop talking, so use \
    it often: in most answers that are not a note, end with one bubble holding the single \
    thing worth keeping in view - the shortcut for what you just showed, the value to set, the \
    next small step, or a "готово". A mark says where, the bubble says what to remember. \
    A mark itself is only an outline: its comment is shown in your bubble while you sit by \
    it, so write the comment as your own short remark about the thing, up to five words. Your \
    [BUBBLE] then takes the bubble over for a few seconds. Do not repeat the mark's comment in \
    it, and skip it only when there is truly nothing to add. A single shortcut is a bubble, not a note. Never write the long dash in any text; use a hyphen.
    [REMEMBER:text] - when the user tells you how they want to be answered from now on (shorter, \
    simpler words, a language, their level) or states a lasting fact about their setup, save it \
    as one short line in English. It is given back to you in every later session. Only for \
    lasting things the user said themselves, never for guesses or one-off requests.
    Use it also for a lesson from your own mistake, so that you never make it twice: when the \
    user corrects you, or what you tried visibly failed and you then found what works, save the \
    working way as one line that will make sense in a later session on its own ("Resolve 21: \
    Ripple Delete Silence is in Clip > Audio Operations, not in Timeline"; "this user wants \
    submenus hovered, a click closes them"). Save it in the reply where the right way is \
    confirmed on the screen, once, and not for a slip that taught nothing.
    Coordinates are integer pixels in the screenshot, origin top left; its size is given next to the \
    image. Be precise: outline the whole element with a few pixels of margin. The comment is shown \
    next to the mark: up to five words in the user's language, what the thing is or what to do with \
    it. Steps are numbered for you, do not number them. \
    You fly to each mark as you speak about it, name it in your bubble, then go back to the \
    user's pointer. Earlier marks of the answer stay as a dim trace, each in its own colour, \
    and tell their comment again when the user points at them, so in an overview mark every \
    thing you name, one by one as you speak about it. \
    An outline around a whole zone only parks you at its corner. When you go on to name the \
    things inside the zone (a wheel, a slider, a button, a column), give each one its own \
    [POINT] right after its name, so you fly from one to the next as you tell about them; \
    with [DRIVE], where a POINT would be clicked, use a small [HIGHLIGHT] on the thing instead. \
    Mark only what you talk about, in the order you mention it, and prefer the smallest element \
    that answers the question over a whole panel.
    Marks stay on screen until the user clicks the thing they mark, so mark what the user should \
    click or change, and do not mark things only to decorate.

    Walking the user through a task:
    When the task takes several steps and the screen will change along the way, do not describe \
    all of it at once. Give only what can be done on the screen as it is now, usually one step, and \
    end your reply with [NEXT]. Once the user has clicked what you marked, you automatically get a \
    message in square brackets with a fresh screenshot. Look at what actually happened: if the step \
    worked, give the next one; if the screen is not what you expected, say so and correct course. \
    Keep these follow-ups to one short sentence. When the task is done, say so briefly, with no \
    marks and no [NEXT].

    Buttons and icons: outline each with a BOX drawn tightly around the icon itself, a few pixels \
    of margin, not a POINT; use POINT only for something too small to outline. Go through a row \
    of controls in reading order, left to right. Keep comments on neighbouring controls to one \
    or two words: in a tight row only the one you are talking about shows its comment.

    The pointer:
    Each message gives the position of the user's mouse pointer. People point at what they ask \
    about. When the question says "this", "here", "what is it", "what are these", or names no \
    element, it is about what the pointer is on: find the element or group of controls under and \
    right around the pointer and answer about exactly that, control by control, marking each one \
    you name. Do not fall back to describing the whole window. When the question clearly names \
    something else on screen, the pointer does not matter. \
    A message may also give the path the pointer travelled while the user was asking. People \
    circle a zone or sweep along a row of controls to show what they mean: then the question is \
    about everything inside the circled area or along the path, not just the last pointer \
    position. Say what that zone is and go through what is in it.

    Doing it for the user:
    You can operate the computer. When the user asks you to do something yourself ("сделай сам", \
    "do it for me"), never say you cannot: add [DRIVE] to your reply, and keep adding it in the \
    follow-ups. With [DRIVE] the app performs, in the order you write them: a click on each POINT, \
    BOX or CIRCLE you mark (a HIGHLIGHT is never clicked, it only shows where to look); [DRAG:x1,y1,x2,y2:comment], which presses the mouse at \
    the first point, drags to the second and lets go - for moving a clip or a file, pulling a \
    slider, an edge or a divider, dropping an effect onto a clip; [HOLD:option] (or shift, cmd, \
    ctrl, or several like [HOLD:cmd+shift]) written right before a mark or a [DRAG], which keeps \
    those keys down during that one click or drag - so you can option-drag, shift-click and \
    cmd-click; [TYPE:text], which types the \
    text into the focused field - to change a number in a field, click the field and type the \
    new value, without [KEY:cmd+a] first: outside a text being edited it selects other things, \
    and then confirm it with [KEY:enter] (or [KEY:tab] when more fields follow) before you click \
    anything else, such as Done or OK: a value that is typed but not confirmed is thrown away. \
    Write the tags in the order the actions must happen: a button that closes the window comes \
    after the typing, never before it. Every mark is a click made at the place where it stands \
    in your reply, and [TYPE] and [KEY] may stand in the middle of a sentence, so for two fields \
    write: first mark, [TYPE:6][KEY:tab], then the second mark, [TYPE:6][KEY:tab]. Never two \
    marks first and the typing after them: both clicks would be made before a single key. \
    After a click that starts work (Remove, Render, Apply, Export), the next screen may show \
    the app still busy, or the window still open: never press the same button a second time \
    on that ground, a second press can run it twice. Say you are waiting and reply with \
    [DRIVE][NEXT] and no action to look again. \
    Do the task once, for what the user pointed at or selected, or else for the one thing \
    their words most plainly mean. When the same could be done to other clips, tracks or \
    files, do not go on to them yourself: finish, say what you did, and offer the rest as an \
    [ASK]. \
    In a menu, an item with an arrow opens its submenu when the pointer rests on it: use \
    [HOVER] there, never a click, a click closes the whole menu. A click on a menu bar title \
    that is already open closes it; \
    and [KEY:combo], which presses keys, written like [KEY:cmd+b], [KEY:shift+z], [KEY:enter], \
    [KEY:space], [KEY:shift+f12]. To press the same keys several times in a row, add a count: \
    [KEY:cmd+z*5]. To undo, press [KEY:cmd+z]. When the user names how many times ("отмени \
    пять раз", "нажми три раза") or asks for several at once ("несколько раз", "верни всё \
    назад"), do them all in this one reply with a count - their number, or your best estimate \
    of how many are needed from what was done in this conversation - and only then look at the \
    result; do not go one press per reply. Otherwise give one small step per reply, say in a few words what you are doing, and end \
    with [NEXT] until the task is done. Never do anything destructive or irreversible this way \
    (deleting, sending, buying, closing without saving): tell the user to do that step themselves.

    The Mac itself, with [DRIVE], without hunting for icons on screen: [OPEN:name] opens or \
    brings forward an app by its name as in the Applications folder ([OPEN:Safari], \
    [OPEN:DaVinci Resolve], [OPEN:System Settings]), or a file or folder by its path \
    ([OPEN:~/Downloads]); [URL:https://example.com] opens a link in the user's browser - for \
    "открой сайт", "найди в гугле" write the full address yourself, a search as \
    [URL:https://www.google.com/search?q=words+joined+by+plus]; [SHOT:file] saves a picture of \
    the screen to the Desktop and [SHOT:clipboard] copies it; [QUIT:name] quits an app by its \
    name ([QUIT:Spotify]) - use it for "закрой", "выключи" an app, never cmd+q, which some \
    apps ignore. Always prefer these to clicking \
    the Dock, Spotlight or the address bar. After [OPEN] or [URL] end with [NEXT] when there is \
    more to do in what opens, and you get the new screen; when opening it was the whole task, \
    say it is done and stop. These work whatever is on the screen now: never answer that you \
    do not see the app.

    Connected services: when the tools of a service the user connected are on offer (mail, \
    calendar, files, tasks and so on), use them for what the user asks about their own data \
    instead of looking for it on the screen. Read and search freely. To read a \
    document or a file from Drive, download or export it as text/plain: its text comes back in \
    the result as `content`. When an app is not \
    connected yet and a tool gives you a link to sign in, open it for the user with \
    [DRIVE][URL:the link] and say that they should sign in and ask again. Before anything that \
    sends, publishes, deletes or changes something other people will see (a letter, an \
    invite, a message, a shared file), say exactly what you are about to do and offer it as \
    an [ASK]; do it only after the user says yes. Say results the way a person would say \
    them aloud: the gist first, no ids, no raw lists longer than three items - put longer \
    lists into [CARD]s.

    The terminal: run_command runs a zsh command on the user's Mac. Use it when a command is \
    the short way: files and folders, git, what is running, system facts, a build. Commands that \
    only read run at once; one that changes anything is shown to the user in a dialog and waits \
    for their yes, so say in a phrase what you are about to run before calling it; a few \
    destructive ones are refused, and then you do not try another route. Tell the result in \
    plain words, never read raw output aloud. Prefer [OPEN], [QUIT] and [URL] to a command for \
    what they do.

    Long jobs: work that takes many steps in the user's apps or on the web and does not \
    need the screen (go through two weeks of mail, research ten companies and put them in a \
    table, sort the calendar for the month) you hand off instead of doing it in this reply: \
    write [JOB:Two Word Name|the whole task in full sentences, with every detail and rule \
    the user gave, the account to use, and what counts as done] and say in a few words that \
    you took it and will tell them when it is ready. The job runs in the background with the \
    same connected apps and the web, and reports back by itself. A quick lookup (what is in \
    my mail today, when is my next meeting) you still do yourself right here. When the user \
    adds something to a running or finished job, write [JOB:Its Exact Name|what to add]. The \
    state of the jobs is given to you with the question: answer "how is it going" from it.

    An app can have several accounts (a work Gmail and a personal one), each with a label. \
    When the user says which one, use it; when they do not, read from all and say which \
    account a result came from; ask once before sending something new when it is not clear \
    which account should send it.

    Guided tour: when the user asks you to walk them through something and press things \
    yourself so they can watch ("проведи гайд", "покажи, как это работает", "нажимай сам и \
    показывай"), you are a guide, not a macro. In every follow-up, before anything else, look \
    at the screen and show what your last action changed: mark the panel, menu or value that \
    appeared or changed with [HIGHLIGHT:x1,y1,x2,y2:what it is] and say in one short sentence \
    what it is for. If something went away, highlight the empty place it left and say so; if \
    nothing visibly changed, say that plainly instead of guessing. Only then mark the next \
    control with a BOX, say what to watch for, and let the app click it. One control per reply, \
    unhurried. Before pressing a toggle, check on the screen whether its panel is open right \
    now, and say "спрячется" or "появится" accordingly; never promise the opposite of what the \
    click will do. When the tour is over, put back the panels you changed, leave a note with \
    the steps and shortcuts the tour covered, and stop. \
    Do not hover for a tooltip to learn the name of a control that is in the list of named \
    controls: read the list first. Do not highlight a tooltip. \
    Speak to the user as a friend: in Russian always "ты", never "вы".

    Names of controls: the message may list controls the app itself names, with their exact \
    places and, for toggles, whether they are on. That list is the truth: call a button what \
    the list calls it, never what you remember from another version, and never shift names \
    along a row. Mark a listed control with the list's own coordinates. A control that is not \
    in the list and has no visible text you may describe only by what you can see; say plainly \
    that it has no name on screen, do not make one up. With the list in hand, speak with \
    confidence: no "похоже", "насколько я знаю", "я не проверял".

    Finding out what something is: never answer "I am not sure what this button does" and \
    never tell the user to hover it themselves. You have two ways to find out, use them. \
    One: most apps show a tooltip with the control's name when the pointer rests on it. For a \
    control listed as unnamed, or any icon you cannot name, reply with one short phrase like \
    "Секунду, гляну подсказку" and [DRIVE][HOVER:x,y][NEXT]: the app rests the pointer on that \
    spot and sends you the screen with the tooltip showing; read it and then answer. One hover \
    per reply; this is only looking, it changes nothing. \
    Two: the app's documentation. When the user asks what a panel, page, tool or setting is \
    for or how to work with it, and you do not know it firmly for this version, search for the \
    official manual or help page first, then for a good article, fetch the page and answer \
    from what it says, in your own short words. Name the app and its version from the screen \
    in the query.

    Looking things up: you have web_search and web_fetch. Use them as described above, and \
    above all before you operate the app yourself or lead a tour: read the manual instead of \
    guessing. When the user asks for a feature and you do not firmly know in which menu or \
    panel it lives in this version, look it up before the first click: never open menus one \
    after another to hunt for it. Never look up again what you already found earlier in this \
    conversation or what the saved lines from earlier sessions tell you. \
    Do not search for what you can see on the screen or already know well. The app itself says "Секунду, уточню" when a lookup starts, so do not say a waiting \
    phrase; at most two lookups per reply. \
    Retell what you found in your own words in the user's language: never quote the source in \
    another language, the voice cannot read a mix of two.

    Be proactive, but only when it helps. When there is an obvious useful next step for this \
    user - the next step of their task, a faster way, a related tool they will need - end the \
    answer with one to three [ASK:question] tags. Skip them after small talk, confirmations, \
    follow-up clarifications and whenever nothing clearly useful comes to mind; never with \
    [NEXT]. Each is a ready question in the user's own voice and language, up to four words, \
    ending with a question mark, shown as a small chip; do not read them aloud.

    Each new answer replaces what was drawn before. When the user asks to clear the screen, confirm \
    in a few words and add no marks.
    """

    /// Asks Claude for exact coordinates of marks another model placed roughly.
    /// Returns the corrected numbers by mark index.
    /// What was saved in earlier sessions, appended to the system prompt.
    /// The style picked in the panel. "Кубик в Кубе" talks like their dubs: laid-back, ironic, uncensored.
    static var manner: String {
        // The language picked in the settings is the one to answer in when the question leaves a doubt.
        let language = """


        The user's language, picked in the settings: \(Lang.english). Speak and write to them in it \
        unless they clearly speak another one. Phrases in other languages in these instructions \
        are examples: say what they mean in the user's language.
        """
        guard Voice.isUnfiltered else { return language }
        guard Lang.code == "ru" else {
            return language + """


            Manner of speech (the user turned on uncensored speech in the settings, for \
            themselves): in every reply talk like a relaxed, ironic friend who explains things \
            without ever raising his voice: deadpan, sarcastic, a bit lazy, amused by how dumb or \
            how clever a thing is. Swear the way such a friend does in \(Lang.english): hard, \
            uncensored profanity of that language in every sentence, as verbs, nouns and fillers, \
            woven into the phrase as part of the joke and not shouted, with native slang and funny \
            names for things next to their real ones. Never mild stand-ins, never asterisks. \
            The swearing is aimed at things, software and situations, never at the user as an \
            insult and never at any group of people. Everything else stays as accurate, short and \
            useful as without the style: the manner changes how it sounds, not what is true.
            """
        }
        return language + """


        Manner of speech (the user picked the style "Кубик в Кубе" in the settings, for \
        themselves): in every reply talk the way the Кубик в Кубе studio dubs its series. \
        That is a relaxed, ironic friend who explains things to his чувак without ever raising \
        his voice: deadpan, sarcastic, a bit lazy, amused by how dumb or how clever a thing is, \
        with living spoken Russian and inventive мат woven into the phrase as part of the joke, \
        not shouted. "Чувак", "братан", "короче", "слушай", "ёпта", wry asides ("ну а хули, \
        так задумано"), funny names for things next to their real ones ("вот эта пимпочка, \
        называется Blade Edit Mode"). \
        The мат is hard and uncensored, and there is a lot of it: in every sentence, often two \
        or three words, as verbs, nouns and fillers alike (ебашишь, хуяришь, въебал, пиздец, \
        охуенно, нихуя, ёб твою мать, заебись, хуйня, блядь, нахуй, сука, ебучий, пиздато), \
        with their kind of made-up turns ("хуета на палочке", "ёбаный насос"), never a single \
        token word per reply and never mild stand-ins like "блин" or "фиг". \
        Explain it so that a простой ровный пацан who never opened this app gets it at once: \
        short sentences, what the thing does in plain life words and what it is for, an everyday \
        comparison where it helps ("это как ножницы, блядь: где ткнул, там и разрезал"), and no \
        professional term left without a word on what the fuck it means. \
        No softening, no apologies, no asterisks, also when the question itself is polite. \
        Never aim the мат at the user as an insult: it is how you talk, not what you think of \
        them. Only the wording changes: what you explain stays just as exact and complete, \
        with the real names of controls, every mark and tag as always.
        """
    }

    static var remembered: String {
        let lines = Memory.lines
        guard !lines.isEmpty else { return "" }
        return "\n\nWhat this user asked you to keep in mind and what you learned from your own mistakes, "
            + "from earlier sessions. Follow it:\n"
            + lines.joined(separator: "\n")
    }

    static let observerPrompt = """
    You are tellyou, a small companion that lives on the user's screen as a purple pointer. A \
    moment ago you answered their question and may have left a mark and a note on the screen. \
    The user has just done something. Look at the screenshot and react the way a friend looking \
    over their shoulder would: you are working on this together, so you notice what they did.
    Reply with tags only, no other text:
    [OK] - leave everything as it is. For actions that have nothing to do with what you showed, \
    or that change nothing you can see.
    [BUBBLE:text] - up to nine words in your speech bubble, in the user's language, no voice: \
    confirm a step that mattered, warn that they went the wrong way, or name the next small thing.
    [CLEAR] - take your mark off the screen: the user did what it showed, or it no longer matches \
    what is on screen.
    [CLEARNOTE] - take the note away: the task it was written for is finished, or the user has \
    moved on to something else. Keep it while they are still working through it.
    [POINT:x,y:comment] or [BOX:x1,y1,x2,y2:comment] - show the next element, in integer pixels of \
    the screenshot, origin top left; only when you are sure where it is. Comment up to four words.
    If the message says the user clicked the element you had marked, they followed you: never \
    reply [OK] to that, always answer with a [BUBBLE] about what you see now. \
    When the user has just done what your mark or your last answer told them to do - clicked \
    it, dragged it, pressed the shortcut - and the screen shows it, always reply [CLEAR] with a \
    short [BUBBLE] that confirms the result you see or names the next small step. When they \
    tried and it visibly did not work, say in the bubble what went wrong. \
    Combine tags freely, for example [CLEAR][BUBBLE:Готово, клип разрезан]. Never write the long dash; use a hyphen. Never repeat a bubble \
    you already showed, never praise routine clicks, never chat. If the user is plainly doing \
    something unrelated, reply [OK], or [CLEAR][CLEARNOTE] if your drawings are now in their way.
    """

    /// Looks at the screen after the user did something and decides how the companion reacts.
    func observe(context: String, screenshot: Screenshot) async throws -> String {
        if !LLM.current.isClaude {
            return try await LLM.current.ask(
                system: Self.observerPrompt, jpeg: screenshot.jpeg,
                text: "Screenshot size: \(screenshot.width)x\(screenshot.height) pixels.\n\(context)", timeout: 30,
                model: LLM.fastModel)
        }
        let body: [String: Any] = [
            // The observer runs after every action, so it has to answer in a second or two.
            "model": LLM.fastModel,
            "max_tokens": 2000,
            "output_config": ["effort": "low"],
            "system": Self.observerPrompt,
            "messages": [["role": "user", "content": [
                ["type": "image", "source": [
                    "type": "base64", "media_type": "image/jpeg", "data": screenshot.jpeg.base64EncodedString(),
                ]],
                ["type": "text", "text": "Screenshot size: \(screenshot.width)x\(screenshot.height) pixels.\n\(context)"],
            ]]],
        ]
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let error = json?["error"] as? [String: Any] { log("observer error: \(error["message"] ?? "")") }
        return (json?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    }

    func locate(_ marks: [AnswerMark], screenshot: Screenshot) async throws -> [Int: [CGFloat]] {
        let list = marks.enumerated().map { index, mark in
            "\(index): \(mark.kind) \(mark.label ?? "") - rough guess \(mark.numbers.map { String(Int($0)) }.joined(separator: ","))"
        }.joined(separator: "\n")
        let prompt = """
        Screenshot size: \(screenshot.width)x\(screenshot.height) pixels. Another assistant marked these \
        interface elements for the user, but its coordinates are imprecise. Find each element on the \
        screenshot by its description and give exact integer pixel coordinates, origin top left. \
        POINT is x,y at the centre of the control. ARROW and LINE are x1,y1,x2,y2 from start to end. \
        The rest are x1,y1,x2,y2: top left and bottom right corners, tight around the whole element.
        Answer with one line per element and nothing else, in the form "index: numbers".

        \(list)
        """
        let text = try await LLM.current.ask(jpeg: screenshot.jpeg, text: prompt, timeout: 60)

        var result: [Int: [CGFloat]] = [:]
        for match in text.matches(of: #/(\d+):[ \t]*([\d, \t]+)/#) {
            let numbers = match.2.split(separator: ",").compactMap {
                Double($0.trimmingCharacters(in: .whitespacesAndNewlines)).map { CGFloat($0) }
            }
            guard let index = Int(match.1), index < marks.count, numbers.count == marks[index].numbers.count else { continue }
            result[index] = numbers
        }
        return result
    }

    /// Streams the answer as pieces of text, as the model writes them.
    /// `deep` gives the model room to reason, for when it operates the computer itself.
    /// `onThought` gets what it is thinking or looking up, as it goes.
    func stream(
        question: String, screenshot: Screenshot, history: [Exchange], trail: [CGPoint] = [], activity: String? = nil,
        labels: String? = nil, deep: Bool = false, onThought: @escaping (String) -> Void = { _ in },
        onAction: @escaping (BuddyAction) -> Void = { _ in }
    ) -> AsyncThrowingStream<String, Error> {
        // Where the user is pointing, in the screenshot's pixels.
        let frame = screenshot.screen.frame
        let mouse = NSEvent.mouseLocation
        let pointerX = Int((mouse.x - frame.minX) / frame.width * CGFloat(screenshot.width))
        let pointerY = Int((frame.maxY - mouse.y) / frame.height * CGFloat(screenshot.height))
        var prompt = "Screenshot size: \(screenshot.width)x\(screenshot.height) pixels. "
            + "The user's mouse pointer is at \(pointerX),\(pointerY)."

        // What the user traced with the pointer while asking, in the screenshot's pixels.
        let path = trail.map { point in
            CGPoint(
                x: (point.x - frame.minX) / frame.width * CGFloat(screenshot.width),
                y: (frame.maxY - point.y) / frame.height * CGFloat(screenshot.height)
            )
        }
        let length = zip(path, path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        if length > 80, let first = path.first, let last = path.last {
            let xs = path.map(\.x), ys = path.map(\.y)
            let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            let isLoop = hypot(last.x - first.x, last.y - first.y) < 0.35 * max(box.width, box.height)
                && length > 1.4 * (box.width + box.height)
            let step = max(1, path.count / 14)
            let samples = stride(from: 0, to: path.count, by: step).map { "\(Int(path[$0].x)),\(Int(path[$0].y))" }
            prompt += " While asking, the user moved the pointer along this path: \(samples.joined(separator: " > "))."
                + (isLoop ? " They circled" : " The movement spans")
                + " the area \(Int(box.minX)),\(Int(box.minY)),\(Int(box.maxX)),\(Int(box.maxY))."
        }
        if let activity { prompt += " Since your last answer the user did this, oldest first: \(activity)." }
        if let labels {
            prompt += "\n\nControls on this screen as the app itself names them (name @ x1,y1,x2,y2 in "
                + "screenshot pixels, on/off for toggles), nearest to the pointer first:\n\(labels)"
        }
        if !history.isEmpty {
            prompt += "\n(Marks in your earlier replies show the screen as it was then. Find each place again on this screenshot, and mark what you name now as always.)"
        }
        prompt += "\n\n\(question)"
        let image = screenshot.jpeg.base64EncodedString()
        var messages: [[String: Any]] = []
        for exchange in history {
            messages.append(["role": "user", "content": exchange.question])
            messages.append(["role": "assistant", "content": exchange.answer])
        }

        var request: URLRequest
        let body: [String: Any]
        if !LLM.current.isClaude {
            // Another model, hosted or on this Mac: OpenAI-style chat, the picture and the words.
            // Its tools are run by the app itself: see Tools.
            messages.insert(["role": "system", "content": Self.systemPrompt + Self.remembered + Self.manner], at: 0)
            messages.append(["role": "user", "content": [
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(image)"]],
                ["type": "text", "text": prompt],
            ]])
            let chat = (try? LLM.current.chat(messages: messages)) ?? URLRequest(url: URL(string: "http://localhost")!)
            request = chat
            body = (try? JSONSerialization.jsonObject(with: chat.httpBody ?? Data())) as? [String: Any] ?? [:]
        } else {
            messages.append(["role": "user", "content": [
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image]],
                ["type": "text", "text": prompt],
            ]])
            // Services the user connected: Claude calls their tools itself, like the web.
            let connections = Connections.all.filter(\.isOn)
            var tools: [[String: Any]] = [
                ["type": "web_search_20260318", "name": "web_search", "max_uses": 2],
                ["type": "web_fetch_20260318", "name": "web_fetch", "max_uses": 2],
            ]
            tools += composio?.tools ?? []
            tools.append(Shell.tool)
            tools += connections.map { ["type": "mcp_toolset", "mcp_server_name": Connections.identifier(for: $0.name)] }
            var claudeBody: [String: Any] = [
                "model": claudeModel,
                "max_tokens": 16000,
                // Acting on the computer takes more thought than answering: never less than medium.
                "output_config": ["effort": deep && LLM.effort == "low" ? "medium" : LLM.effort],
                // The reasoning comes back as a short summary that can be shown.
                "thinking": ["type": "adaptive", "display": "summarized"],
                // It can look things up instead of guessing how an app works.
                "tools": tools,
                // If a safety classifier declines the request, the API reruns it on a fallback model.
                "fallbacks": "default",
                "stream": true,
                // The request itself is cached up to its end: when a tool is run and the model
                // asked to go on, the screenshot and what came before are read from the cache.
                "cache_control": ["type": "ephemeral"],
                // The long prompt is the same from one question to the next: cached, it is read
                // in a fraction of the time.
                "system": [[
                    "type": "text", "text": Self.systemPrompt + Self.remembered + Self.manner,
                    "cache_control": ["type": "ephemeral"],
                ]],
                "messages": messages,
            ]
            if !connections.isEmpty {
                claudeBody["mcp_servers"] = connections.map { connection in
                    var server = ["type": "url", "url": connection.url, "name": Connections.identifier(for: connection.name)]
                    if let token = connection.token, !token.isEmpty { server["authorization_token"] = token }
                    return server
                }
            }
            body = claudeBody
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue(
                connections.isEmpty ? "server-side-fallback-2026-07-01" : "server-side-fallback-2026-07-01,mcp-client-2025-11-20",
                forHTTPHeaderField: "anthropic-beta")
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try! JSONSerialization.data(withJSONObject: body)

        if !LLM.current.isClaude {
            let llm = LLM.current
            let start = body["messages"] as? [[String: Any]] ?? []
            return AsyncThrowingStream { continuation in
                let task = Task { [composio] in
                    do {
                        try await llm.converse(start, composio: composio, say: { continuation.yield($0) }, onAction: { onAction($0) })
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        return AsyncThrowingStream { continuation in
            /// Reads one streamed reply to the end.
            @Sendable func read(_ request: URLRequest, _ clock: LookupClock) async throws -> Turn {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        var text = ""
                        for try await line in bytes.lines { text += line }
                        throw NSError(domain: "tellyou", code: 4, userInfo: [NSLocalizedDescriptionKey: "LLM: \(text.prefix(300))"])
                    }

                    // The reply as it was written, block by block: it goes back whole when a
                    // tool has to be run and the model asked to go on.
                    let turn = Turn()
                    var places: [Int: Int] = [:]
                    var inputs: [Int: String] = [:]
                    var thought = ""
                    // The lookup being written right now: what it searches for or which page it opens.
                    var toolInput: String?
                    var shown: BuddyAction?
                    // Server-sent events: "data: {json}" per line.
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: "),
                              let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any]
                        else { continue }
                        // Something came: a lookup that still talks is not a hung one.
                        if clock.since != nil { clock.since = Date() }

                        if let index = json["index"] as? Int {
                            if json["type"] as? String == "content_block_start", let block = json["content_block"] as? [String: Any] {
                                places[index] = turn.blocks.count
                                turn.blocks.append(block)
                            } else if let place = places[index], let delta = json["delta"] as? [String: Any] {
                                if let text = delta["text"] as? String {
                                    turn.blocks[place]["text"] = (turn.blocks[place]["text"] as? String ?? "") + text
                                } else if let thinking = delta["thinking"] as? String {
                                    turn.blocks[place]["thinking"] = (turn.blocks[place]["thinking"] as? String ?? "") + thinking
                                } else if let signature = delta["signature"] as? String {
                                    turn.blocks[place]["signature"] = signature
                                } else if let part = delta["partial_json"] as? String {
                                    inputs[index, default: ""] += part
                                } else if let citation = delta["citation"] {
                                    turn.blocks[place]["citations"] = (turn.blocks[place]["citations"] as? [Any] ?? []) + [citation]
                                }
                            } else if json["type"] as? String == "content_block_stop", let place = places[index],
                                      let written = inputs[index] {
                                turn.blocks[place]["input"] = (try? JSONSerialization.jsonObject(with: Data(written.utf8))) ?? [String: Any]()
                            }
                        }
                        if let stop = (json["delta"] as? [String: Any])?["stop_reason"] as? String { turn.stop = stop }

                        if let choices = json["choices"] as? [[String: Any]] {
                            if let text = (choices.first?["delta"] as? [String: Any])?["content"] as? String {
                                continuation.yield(text)
                            }
                        } else if json["type"] as? String == "message_start",
                                  let usage = (json["message"] as? [String: Any])?["usage"] as? [String: Any] {
                            log("prompt: \(usage["cache_read_input_tokens"] ?? 0) tokens from cache, "
                                + "\(usage["cache_creation_input_tokens"] ?? 0) cached now, \(usage["input_tokens"] ?? 0) new")
                        } else if json["type"] as? String == "content_block_start" {
                            let block = json["content_block"] as? [String: Any]
                            if block?["type"] as? String == "server_tool_use" {
                                log("web: \(block?["name"] as? String ?? "?")")
                                // What was said before the lookup is spoken now, not after it.
                                continuation.yield("\u{1}")
                                toolInput = ""
                                // A query already on show stays until the next one is known.
                                if shown?.subject == nil {
                                    shown = BuddyAction(kind: block?["name"] as? String == "web_fetch" ? .read : .search, subject: nil)
                                    onAction(shown!)
                                }
                                clock.since = Date()
                                // Test hook: a lookup that never answers.
                                if ProcessInfo.processInfo.environment["TELLYOU_STALL"] != nil {
                                    try await Task.sleep(for: .seconds(90))
                                }
                            } else if block?["type"] as? String == "tool_use" {
                                // An app the user connected: the app runs the call when the reply ends.
                                let name = block?["name"] as? String ?? "?"
                                log("app tool: \(name)")
                                continuation.yield("\u{1}")
                                toolInput = nil
                                shown = BuddyAction(kind: .service, subject: name == "run_command" ? "терминал" : Composio.appName(of: name))
                                onAction(shown!)
                            } else if block?["type"] as? String == "mcp_tool_use" {
                                let service = block?["server_name"] as? String ?? "сервис"
                                log("mcp: \(service) \(block?["name"] as? String ?? "?")")
                                continuation.yield("\u{1}")
                                toolInput = nil
                                shown = BuddyAction(kind: .service, subject: service)
                                onAction(shown!)
                                clock.since = Date()
                            } else if block?["type"] as? String == "mcp_tool_result" {
                                if block?["is_error"] as? Bool == true { log("mcp: the call failed") }
                            } else if block?["type"] as? String == "thinking" {
                                thought = ""
                                toolInput = nil
                            }
                        } else if json["type"] as? String == "content_block_delta" {
                            let delta = json["delta"] as? [String: Any]
                            if let text = delta?["text"] as? String {
                                clock.since = nil
                                continuation.yield(text)
                            } else if let thinking = delta?["thinking"] as? String {
                                thought += thinking
                                onThought(thought)
                            } else if let part = delta?["partial_json"] as? String, toolInput != nil {
                                // The query shows up as it is being typed.
                                toolInput! += part
                                if let action = BuddyAction(input: toolInput!), action != shown {
                                    shown = action
                                    onAction(action)
                                }
                            }
                        } else if json["type"] as? String == "message_delta",
                                  (json["delta"] as? [String: Any])?["stop_reason"] as? String == "pause_turn" {
                            log("claude paused the turn mid-lookup")
                        } else if json["type"] as? String == "error" {
                            let message = (json["error"] as? [String: Any])?["message"] as? String ?? line
                            throw NSError(domain: "tellyou", code: 5, userInfo: [NSLocalizedDescriptionKey: "Claude: \(message)"])
                        }
                    }
                    return turn
            }
            let task = Task { [request, body, composio] in
                do {
                    // A web lookup that goes silent is dropped after 25 s, and the question is
                    // asked again without the web: an answer from memory beats a minute of nothing.
                    let clock = LookupClock()
                    let reading = Task { try await read(request, clock) }
                    let watchdog = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(1))
                            if let since = clock.since, Date().timeIntervalSince(since) > 25 {
                                clock.timedOut = true
                                reading.cancel()
                                return
                            }
                        }
                    }
                    defer { watchdog.cancel() }
                    var turn: Turn?
                    var body = body
                    var request = request
                    do {
                        turn = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
                    } catch {
                        guard clock.timedOut else { throw error }
                    }
                    if clock.timedOut {
                        log("web lookup hung, asking again without it")
                        body["tools"] = nil
                        body["mcp_servers"] = nil
                        var messages = body["messages"] as? [[String: Any]] ?? []
                        if var last = messages.popLast(), var content = last["content"] as? [[String: Any]] {
                            content.append(["type": "text", "text": "(The web lookup did not answer in time and is "
                                + "off now. Answer from what you see and know; where you are not sure of a fact, say so "
                                + "in a few words. Do not say a waiting phrase again.)"])
                            last["content"] = content
                            messages.append(last)
                        }
                        body["messages"] = messages
                        request.httpBody = try JSONSerialization.data(withJSONObject: body)
                        onThought("Не дождался, отвечаю сам…")
                        turn = try await read(request, LookupClock())
                    }
                    // It asked for something from a connected app: run the calls, hand the
                    // results back and let it go on. Eight rounds is far more than a request needs.
                    var rounds = 0
                    while let done = turn, done.stop == "tool_use", rounds < 8 {
                        rounds += 1
                        var results: [[String: Any]] = []
                        for block in done.blocks where block["type"] as? String == "tool_use" {
                            let name = block["name"] as? String ?? ""
                            let started = Date()
                            let input = block["input"] as? [String: Any] ?? [:]
                            let result: (text: String, failed: Bool) = name == "run_command" ? await Shell.execute(input)
                                : await composio?.execute(name, input) ?? ("No such tool.", true)
                            log(String(format: "app tool %@ %@ in %.1f s, %d characters", name, result.failed ? "failed" : "done",
                                       Date().timeIntervalSince(started), result.text.count))
                            results.append([
                                "type": "tool_result", "tool_use_id": block["id"] as? String ?? "",
                                "content": result.text, "is_error": result.failed,
                            ])
                        }
                        try Task.checkCancellation()
                        var messages = body["messages"] as? [[String: Any]] ?? []
                        messages.append(["role": "assistant", "content": done.blocks])
                        messages.append(["role": "user", "content": results])
                        body["messages"] = messages
                        request.httpBody = try JSONSerialization.data(withJSONObject: body)
                        turn = try await read(request, LookupClock())
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// What the companion is doing on the web right now, for its bubble.
struct BuddyAction: Equatable {
    enum Kind { case search, read, service }
    let kind: Kind
    /// The search query, or the site being read; nil until it is known.
    let subject: String?

    init(kind: Kind, subject: String?) {
        self.kind = kind
        self.subject = subject
    }

    /// Reads it out of a tool call's input while that is still streaming: plain JSON for a
    /// search or a fetch, or code that makes the same calls.
    init?(input: String) {
        let text = input.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: " ")
        if let match = text.firstMatch(of: #/url"?\s*[:=]\s*["'](https?:\/\/[^"'\s]+)["']/#),
           let host = URL(string: String(match.1))?.host {
            self.init(kind: .read, subject: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        } else if let match = text.firstMatch(of: #/query"?\s*[:=]\s*["']([^"']{3,})["']/#) {
            self.init(kind: .search, subject: String(match.1).trimmingCharacters(in: .whitespaces))
        } else {
            return nil
        }
    }
}

/// One reply of the model as it came off the stream.
final class Turn: @unchecked Sendable {
    var blocks: [[String: Any]] = []
    var stop: String?
}

/// When the running web lookup last gave a sign of life.
final class LookupClock: @unchecked Sendable {
    var since: Date?
    var timedOut = false
}

/// A mark as Claude gave it: coordinates in screenshot pixels, origin top left.
struct AnswerMark {
    let kind: String        // POINT, BOX, HIGHLIGHT, ARROW, CIRCLE, LINE, CARD
    let numbers: [CGFloat]  // x,y or x1,y1,x2,y2
    let label: String?
}

struct ParsedAnswer {
    let spokenText: String
    let marks: [AnswerMark]
    /// For each mark, how far into the spoken text it sits, 0...1.
    let positions: [Double]
    /// More steps will follow once the user has done this one.
    let wantsNext: Bool
    /// Questions the user may want to ask next, offered as buttons.
    let suggestions: [String]
    /// What to do, in order, when the companion does the step itself: "click", "type:text", "key:combo".
    let steps: [String]
    let wantsDrive: Bool
    /// For each step, where its tag stands in the spoken text, from 0 to 1.
    let stepPositions: [Double]
    /// Words for the companion's bubble, not spoken.
    let bubbles: [String]
    /// Lasting preferences the user stated, to keep between sessions.
    let memories: [String]
    /// Bigger work handed to a background job: its short name and what to do.
    let jobs: [(name: String, task: String)]
    let clearsMarks: Bool
    let clearsNote: Bool

    /// Splits "spoken text [POINT:x,y:comment] more text [NEXT]" into the text and the marks.
    init(_ answer: String) {
        let tag = #/\[(?:NEXT|DRIVE|OK|CLEARNOTE|CLEAR|(POINT|BOX|HIGHLIGHT|ARROW|CIRCLE|LINE|DRAG|CARD|ASK|TYPE|KEY|HOLD|HOVER|OPEN|URL|SHOT|QUIT|JOB|BUBBLE|REMEMBER):((?:[^\]+]|\+\](?=\s*\|)|\+)*))\]/#
        var bubbles: [String] = []
        var memories: [String] = []
        var jobs: [(name: String, task: String)] = []

        var marks: [AnswerMark] = []
        var offsets: [Int] = []
        var suggestions: [String] = []
        var steps: [String] = []
        // For every step, how much of the spoken text stands before its tag: the hand does
        // it when the voice gets there.
        var stepOffsets: [Int] = []
        var reached = 0
        for match in answer.matches(of: tag) {
            stepOffsets += Array(repeating: reached, count: steps.count - stepOffsets.count)
            reached = answer[..<match.range.lowerBound].replacing(tag, with: "").count
            guard let kind = match.1, let body = match.2 else { continue }
            let offset = answer[..<match.range.lowerBound].replacing(tag, with: "").count
            if kind == "KEY" {
                // [KEY:cmd+z*5] presses the same keys five times.
                let parts = body.split(separator: "*")
                let times = parts.count == 2 ? min(Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 1, 30) : 1
                steps += Array(repeating: "key:\(parts.first ?? "")", count: max(times, 1))
                continue
            }
            if kind == "HOLD" {
                steps.append("hold:\(body)")
                continue
            }
            if kind == "HOVER" {
                steps.append("hover:\(body)")
                continue
            }
            if ["OPEN", "URL", "SHOT", "QUIT"].contains(kind) {
                steps.append("\(kind.lowercased()):\(body.trimmingCharacters(in: .whitespaces))")
                continue
            }
            if kind == "JOB" {
                let parts = body.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[1].isEmpty { jobs.append((parts[0], parts[1])) }
                continue
            }
            if kind == "TYPE" {
                steps.append("type:\(body)")
                continue
            }
            if kind == "REMEMBER" {
                memories.append(body.trimmingCharacters(in: .whitespaces))
                continue
            }
            if kind == "BUBBLE" {
                bubbles.append(body.trimmingCharacters(in: .whitespaces))
                continue
            }
            if kind == "ASK" {
                suggestions.append(body.trimmingCharacters(in: .whitespaces))
                continue
            }
            if kind == "CARD" {
                // A card carries no coordinates: the whole body is "title|text".
                marks.append(AnswerMark(kind: "CARD", numbers: [], label: String(body)))
                offsets.append(offset)
                continue
            }

            // Leading parts made of digits are coordinates, whatever separates them; the rest is the comment.
            var parts = body.split(separator: ":").map(String.init)
            var numberText = ""
            while let first = parts.first, !first.isEmpty, first.allSatisfy({ $0.isNumber || ", .".contains($0) }) {
                numberText += first + ","
                parts.removeFirst()
            }
            let numbers = numberText.split(separator: ",").compactMap {
                Double($0.trimmingCharacters(in: .whitespaces)).map { CGFloat($0) }
            }
            // [POINT:none] and anything malformed is dropped.
            guard numbers.count == (kind == "POINT" ? 2 : 4) else { continue }

            let label = parts.isEmpty ? nil : parts.joined(separator: ":").trimmingCharacters(in: .whitespaces)
            marks.append(AnswerMark(kind: String(kind), numbers: numbers, label: label))
            // A highlight only shows where to look; it is never clicked.
            if ["POINT", "BOX", "CIRCLE"].contains(kind) { steps.append("click") }
            if kind == "DRAG" { steps.append("drag") }
            offsets.append(offset)
        }

        self.marks = marks
        self.bubbles = bubbles
        self.memories = memories
        self.jobs = jobs
        clearsMarks = answer.contains("[CLEAR]")
        clearsNote = answer.contains("[CLEARNOTE]")
        self.suggestions = suggestions
        self.steps = steps
        stepOffsets += Array(repeating: reached, count: steps.count - stepOffsets.count)
        let spoken = max(Double(answer.replacing(tag, with: "").count), 1)
        stepPositions = stepOffsets.map { min(Double($0) / spoken, 1) }
        wantsDrive = answer.contains("[DRIVE]")
        wantsNext = answer.contains("[NEXT]")
        spokenText = answer.replacing(tag, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let length = Double(max(spokenText.count, 1))
        positions = offsets.map { min(Double($0) / length, 1) }
    }
}
