@preconcurrency import MultipeerConnectivity
import AppKit
import Combine
import Foundation

struct NearbyRoom: Identifiable, Equatable {
    let id: String
    let title: String
    let host: String
}

/// The sheet previews exactly what nearby browsers can see before joining.
struct CollaborationAdvertisement {
    let roomID: UUID
    let title: String
    let peerName: String

    var discoveryInfo: [String: String] {
        ["room": roomID.uuidString, "title": title]
    }

    init(roomID: UUID, displayName: String, sessionName: String = "") {
        self.roomID = roomID
        // A DNS-SD TXT string includes the key and "=" in its 255-byte limit.
        let name = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = Self.boundedName(name.prefix(70), maxBytes: 255 - "title=".utf8.count)
        title = prefix.isEmpty ? String(localized: "共同編集セッション") : prefix
        peerName = Self.peerDisplayName(displayName, id: roomID)
    }

    static func peerDisplayName(_ name: String, id: UUID = UUID()) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = boundedName(clean[...], maxBytes: 58)
        return (prefix.isEmpty ? "Writer" : prefix) + "-" + id.uuidString.prefix(4)
    }

    private static func boundedName(_ name: Substring, maxBytes: Int) -> String {
        var result = ""
        for character in name {
            guard result.utf8.count + character.utf8.count <= maxBytes else { break }
            result.append(character)
        }
        return result
    }
}

enum CollaborationPacket: Codable {
    case state(CollaborativeDocument)
    case delta(CollaborativeDocument.Delta)
    case statePart(id: UUID, index: Int, count: Int, bytes: Data)

    static let maximumBytes = 5_000_000
    // Leave room for Base64 and JSON. Six parts cover 50,000 ordinary atoms
    // plus comments while bounding incomplete transfers per connected peer.
    static let partBytes = 3_000_000
    static let maximumParts = 6

    func transmit(_ send: (Data) throws -> Void) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(self)
        if data.count <= Self.maximumBytes {
            try send(data)
            return
        }
        guard case .state = self, data.count <= Self.maximumParts * Self.partBytes else {
            throw TransferError.tooLarge
        }
        let id = UUID()
        let count = (data.count + Self.partBytes - 1) / Self.partBytes
        for index in 0..<count {
            let start = index * Self.partBytes
            let end = min(start + Self.partBytes, data.count)
            let part = Self.statePart(id: id, index: index, count: count, bytes: data.subdata(in: start..<end))
            let encoded = try encoder.encode(part)
            guard encoded.count <= Self.maximumBytes else { throw TransferError.tooLarge }
            try send(encoded)
        }
    }

    private enum TransferError: LocalizedError {
        case tooLarge
        var errorDescription: String? {
            String(localized: "共有データが上限を超えたため、変更を送信できませんでした。")
        }
    }
}

/// Reliable delivery preserves order. A new first part supersedes an interrupted transfer.
private struct StateTransfer {
    let id: UUID
    let count: Int
    var data = Data()
    var nextIndex = 0
}

/// Multipeer explicitly permits answering invitations later; this box moves its callback to the main actor.
private final class InvitationReply: @unchecked Sendable {
    let handler: (Bool, MCSession?) -> Void
    init(_ handler: @escaping (Bool, MCSession?) -> Void) { self.handler = handler }
}

@MainActor
final class CollaborationSession: NSObject, ObservableObject {
    enum Role { case host, guest }
    @Published private(set) var role: Role?
    @Published private(set) var code = ""
    @Published private(set) var pendingTextID: UUID?
    @Published private(set) var canSendChanges = false
    @Published private(set) var comments: [CollaborativeDocument.Comment] = []
    @Published private(set) var nearbyRooms: [NearbyRoom] = []
    @Published private(set) var participantNames: [String] = []
    @Published var error: String?

    private var transfers: [MCPeerID: StateTransfer] = [:]
    private var document: CollaborativeDocument?
    private var peerID: MCPeerID?
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var foundPeers: [String: MCPeerID] = [:]
    private var roomID: UUID?
    private var isApplyingText = false
    private var activeTitle = ""
    /// Bonjour type for Multipeer Connectivity; Support/Info.plist must list `_<type>._tcp` and `_<type>._udp`.
    static let serviceType = "mktown-collab"

    var isActive: Bool { role != nil }
    var isHost: Bool { role == .host }
    var roomTitle: String { activeTitle }

    func host(text: String, advertisement: CollaborationAdvertisement) {
        guard text.count <= 20_000 else {
            error = String(localized: "共同編集は20,000文字以下の文書で開始できます。")
            return
        }
        stop()
        let room = advertisement.roomID
        let peer = MCPeerID(displayName: advertisement.peerName)
        let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        let advertiser = MCNearbyServiceAdvertiser(peer: peer,
            discoveryInfo: advertisement.discoveryInfo,
            serviceType: Self.serviceType)
        advertiser.delegate = self
        self.peerID = peer
        self.session = session
        self.advertiser = advertiser
        roomID = room
        activeTitle = advertisement.title
        code = String(format: "%06d", Int.random(in: 0...999_999))
        document = CollaborativeDocument(text: text, roomID: room, siteID: UUID().uuidString)
        comments = []
        role = .host
        canSendChanges = true
        advertiser.startAdvertisingPeer()
    }

    func browse(displayName: String) {
        if browser != nil { return }
        if peerID == nil {
            let peer = MCPeerID(displayName: CollaborationAdvertisement.peerDisplayName(displayName))
            peerID = peer
            let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.session = session
        }
        guard let peerID else { return }
        let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
        browser.delegate = self
        self.browser = browser
        browser.startBrowsingForPeers()
    }

    func join(room: NearbyRoom, code: String) {
        guard let target = foundPeers[room.id], let session,
              let id = UUID(uuidString: room.id), code.count == 6,
              code.allSatisfy(\.isNumber) else { return }
        beginGuestSession(roomID: id, title: room.title, code: code)
        browser?.invitePeer(target, to: session, withContext: Data(code.utf8), timeout: 30)
    }

    func beginGuestSession(roomID id: UUID, title: String, code: String) {
        canSendChanges = false
        pendingTextID = nil
        transfers.removeAll()
        self.code = code
        roomID = id
        activeTitle = title
        document = CollaborativeDocument(text: "", roomID: id, siteID: UUID().uuidString)
        role = .guest
    }

    func reconnect() {
        guard role == .guest, let roomID, let session,
              let target = foundPeers[roomID.uuidString],
              session.connectedPeers.isEmpty else { return }
        browser?.invitePeer(target, to: session, withContext: Data(code.utf8), timeout: 30)
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        advertiser = nil
        browser = nil
        session = nil
        peerID = nil
        foundPeers = [:]
        nearbyRooms = []
        participantNames = []
        transfers.removeAll()
        document = nil
        role = nil
        roomID = nil
        code = ""
        activeTitle = ""
        pendingTextID = nil
        canSendChanges = false
        comments = []
    }

    func applyPendingText(_ apply: (String) -> Bool) {
        // didChangeText can synchronously trigger another attempt while the editor is updating.
        guard let id = pendingTextID, let document, !isApplyingText else { return }
        isApplyingText = true
        defer { isApplyingText = false }
        guard apply(document.text), pendingTextID == id else { return }
        pendingTextID = nil
        if !canSendChanges { canSendChanges = true }
    }

    @discardableResult
    func localChange(_ text: String) -> CollaborativeDocument.Delta? {
        guard var document, canSendChanges else { return nil }
        guard text.count <= 20_000, document.atomCount <= 50_000 else {
            stop()
            error = String(localized: "共同編集の上限に達したため、接続を終了しました。文書の編集は続けられます。")
            return nil
        }
        let delta = document.edit(to: text)
        guard document.atomCount <= 50_000 else {
            stop()
            error = String(localized: "共同編集の上限に達したため、接続を終了しました。文書の編集は続けられます。")
            return nil
        }
        guard !delta.isEmpty else { return nil }
        self.document = document
        if pendingTextID != nil { pendingTextID = nil }
        send(.delta(delta))
        return delta
    }

    func addComment(author: String, text: String, utf16Range: NSRange) {
        guard canSendChanges, var document,
              let range = document.characterRange(for: utf16Range),
              let delta = document.addComment(author: author, text: text, range: range) else { return }
        self.document = document
        comments = document.comments
        send(.delta(delta))
    }

    func reply(to id: UUID, author: String, text: String) {
        guard canSendChanges, var document, let delta = document.reply(to: id, author: author, text: text) else { return }
        self.document = document
        comments = document.comments
        send(.delta(delta))
    }

    func resolve(_ id: UUID) {
        guard canSendChanges, var document, let delta = document.resolveComment(id) else { return }
        self.document = document
        comments = document.comments
        send(.delta(delta))
    }

    private func send(_ packet: CollaborationPacket, to peers: [MCPeerID]? = nil) {
        guard canSendChanges, let session else { return }
        let recipients = peers ?? session.connectedPeers
        guard !recipients.isEmpty else { return }
        transmit(packet) { try session.send($0, toPeers: recipients, with: .reliable) }
    }

    func transmit(_ packet: CollaborationPacket, using send: (Data) throws -> Void) {
        do { try packet.transmit(send) }
        catch { self.error = error.localizedDescription }
    }

    private func decode(_ data: Data, from peer: MCPeerID) -> CollaborationPacket? {
        let decoder = JSONDecoder()
        guard data.count <= CollaborationPacket.maximumBytes,
              let packet = try? decoder.decode(CollaborationPacket.self, from: data) else { return nil }
        guard case let .statePart(id, index, count, bytes) = packet else {
            if case .state = packet { transfers[peer] = nil }
            return packet
        }

        var transfer = transfers.removeValue(forKey: peer)
        if index == 0 { transfer = StateTransfer(id: id, count: count) }
        guard var current = transfer, current.id == id, current.count == count,
              (2...CollaborationPacket.maximumParts).contains(count),
              current.nextIndex == index, !bytes.isEmpty, bytes.count <= CollaborationPacket.partBytes else {
            return nil
        }
        current.data.append(bytes)
        current.nextIndex += 1
        if current.nextIndex < count {
            transfers[peer] = current
            return nil
        }
        guard let full = try? decoder.decode(CollaborationPacket.self, from: current.data),
              case .state = full else { return nil }
        return full
    }

    func receive(_ data: Data, from peer: MCPeerID) {
        guard var document, let packet = decode(data, from: peer) else { return }
        let previousText = document.text
        var relay: CollaborationPacket?
        switch packet {
        case .statePart: return // Handled by decode before merging.
        case .state(let incoming):
            guard incoming.roomID == document.roomID else { return }
            document.merge(incoming)
            if isHost { relay = .state(document) }
        case .delta(let delta):
            guard delta.inserts.count <= 50_000, delta.deletes.count <= 50_000,
                  delta.comments.count <= 1_000 else { return }
            document.apply(delta)
            if isHost { relay = packet }
        }
        let text = document.text
        guard document.atomCount <= 50_000, text.count <= 20_000 else {
            error = String(localized: "受信した文書が共同編集の上限を超えています。")
            return
        }
        self.document = document
        // A delta may precede the first full state. Merge it but wait for that state
        // before replacing the guest's document, even when the shared text is empty.
        if !canSendChanges, pendingTextID == nil {
            if case .state = packet { pendingTextID = UUID() }
        } else if !MarkdownTextFormat.identicalText(previousText, text) {
            pendingTextID = UUID()
        }
        comments = document.comments
        if let relay {
            send(relay, to: session?.connectedPeers.filter { $0 != peer })
        }
    }
}

extension CollaborationSession: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                                didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?,
                                invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let reply = InvitationReply(invitationHandler)
        Task { @MainActor in
            guard self.advertiser === advertiser else {
                reply.handler(false, nil)
                return
            }
            let supplied = context.flatMap { String(data: $0, encoding: .utf8) }
            let allowed = self.isHost && supplied == self.code && self.session != nil
            reply.handler(allowed, allowed ? self.session : nil)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                                didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in
            if self.advertiser === advertiser { self.error = error.localizedDescription }
        }
    }
}

extension CollaborationSession: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                             withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            guard let id = info?["room"], UUID(uuidString: id) != nil,
                  let title = info?["title"] else { return }
            self.foundPeers[id] = peerID
            self.nearbyRooms.removeAll { $0.id == id }
            self.nearbyRooms.append(NearbyRoom(id: id, title: title, host: peerID.displayName))
            if self.role == .guest, self.roomID?.uuidString == id { self.reconnect() }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.nearbyRooms.removeAll { $0.host == peerID.displayName }
            self.foundPeers = self.foundPeers.filter { $0.value != peerID }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser,
                             didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in
            if self.browser === browser { self.error = error.localizedDescription }
        }
    }
}

extension CollaborationSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID,
                             didChange state: MCSessionState) {
        Task { @MainActor in
            guard self.session === session else { return }
            if state == .notConnected { self.transfers[peerID] = nil }
            self.participantNames = session.connectedPeers.map(\.displayName).sorted()
            if state == .connected, let document = self.document {
                self.send(.state(document), to: [peerID])
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in
            if self.session === session { self.receive(data, from: peerID) }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream,
                             withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
