import Foundation
import TelegramShell

/// The demo conversation: a design team looking at the user's deck before tomorrow's review. Max's verdict was sent at
/// 14:02 and edited five times; the last edit made it kind. Demo only. Avatars: App/Avatars (see its CREDITS.md),
/// emoji avatars and initials, the mix a real group has.
@MainActor
enum DemoCrit {
    static let yuliya = DemoPeer(name: "Yuliya Miniuk", avatar: "AvatarYuliya", colorIndex: 0)
    static let john = DemoPeer(name: "John Ivanov", colorIndex: 4)
    static let emma = DemoPeer(name: "Emma Larsen", avatar: "emma.jpg", colorIndex: 2)
    static let max = DemoPeer(name: "Max Weber", avatar: "max.jpg", colorIndex: 1)
    static let anya = DemoPeer(name: "Anya Sokolova", avatar: "anya.jpg", colorIndex: 6)
    static let leo = DemoPeer(name: "Leo Marin", emoji: "🦊", colorIndex: 3)
    static let mira = DemoPeer(name: "Mira Costa", avatar: "mira.jpg", colorIndex: 0)
    static let nick = DemoPeer(name: "Nick Petrov", avatar: "nick.jpg", colorIndex: 4)
    static let sara = DemoPeer(name: "Sara Kim", emoji: "🐼", colorIndex: 2)

    static let members = [yuliya, john, emma, max, anya, leo, mira, nick, sara]
    static let peer = DemoPeer(name: "Design Crit", emoji: "🎨", colorIndex: 5, status: "10 members, 6 online")

    /// Max's message as it was sent and after each edit. The app would keep these as edits arrive; Telegram keeps
    /// none (an edit replaces the text).
    static let versions: [(time: String, text: String)] = [
        ("14:02", "Honestly, your presentation was way too long and kind of boring"),
        ("14:02", "Honestly, your presentation was too long and a bit boring"),
        ("14:03", "Honestly, your presentation was a bit long"),
        ("14:04", "Honestly, your presentation was a bit long, but the charts were nice"),
        ("14:05", "Honestly, your presentation was good, and the charts were nice"),
        ("14:07", "Honestly, your presentation was great 🔥"),
    ]

    static let edited: DemoMessage = {
        var message = DemoMessage(versions.last!.text, outgoing: false, at: versions.first!.time, author: max.name)
        message.editDate = DemoMessage("", outgoing: false, at: versions.last!.time).date
        return message
    }()

    private static func incoming(_ text: String, _ member: DemoPeer, _ time: String) -> DemoMessage {
        DemoMessage(text, outgoing: false, at: time, author: member.name)
    }

    static let chat = DemoChat(peer: peer, messages: [
        DemoMessage("Here's the deck for tomorrow's review. Be honest 🙏", outgoing: true, at: "13:48"),
        incoming("Opening it now", emma, "13:49"),
        incoming("Slide 12 is 🔥", leo, "13:52"),
        incoming("Is it the version with the new onboarding?", anya, "13:54"),
        DemoMessage("Yes, v3 with the shorter flow", outgoing: true, at: "13:55"),
        incoming("Love the colors", mira, "13:58"),
        incoming("Loved the charts 👍", nick, "14:01"),
        edited,
    ], members: members)
}
