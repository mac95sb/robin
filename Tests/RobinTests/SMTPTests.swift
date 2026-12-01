import Foundation
import NIOCore
import NIOPosix
import NIOSSL
@testable import Robin
import Testing

@Suite("SMTP transport")
struct SMTPTests {
  @Test(arguments: [
    String(repeating: "x", count: 4_097),
    Array(repeating: "220-more", count: 130).joined(separator: "\r\n"),
  ])
  func rejectsOversizedResponses(_ greeting: String) async throws {
    let server = try await SMTPTestServer(credentials: nil, greeting: greeting)
    let address = try EmailAddress("sender@example.com")
    let sender = try SMTPEmailSender(
      configuration: .init(
        host: "127.0.0.1", port: server.port, security: .plain, defaultSender: address))
    let message = try MailMessage(
      from: address, to: address, subject: "Limits",
      text: "Test", html: "<p>Test</p>")
    await #expect(throws: SMTPError.responseTooLarge) {
      try await sender.send(message)
    }
    try await sender.shutdown()
    try await server.shutdown()
  }

  @Test func sendsThroughLoopbackWithoutAuthentication() async throws {
    let server = try await SMTPTestServer(credentials: nil)
    let senderAddress = try EmailAddress("sender@example.com")
    let sender = try SMTPEmailSender(configuration: .init(host: "127.0.0.1", port: server.port,
      security: .plain, defaultSender: senderAddress))
    let message = try MailMessage(from: senderAddress, to: try EmailAddress("person@example.com"),
      subject: "SMTP test", text: "Hello", html: "<p>Hello</p>")
    try await sender.send(message)
    try await sender.shutdown()
    try await server.shutdown()
  }

  @Test func sendsWithVerifiedSTARTTLSAndImplicitTLS() async throws {
    let certificateURL = Bundle.module.url(forResource: "localhost-cert", withExtension: "pem", subdirectory: "Fixtures")!
    let keyURL = Bundle.module.url(forResource: "localhost-key", withExtension: "pem", subdirectory: "Fixtures")!
    let certificate = try NIOSSLCertificate.fromPEMFile(certificateURL.path)[0]
    let key = try NIOSSLPrivateKey(file: keyURL.path, format: .pem)
    let serverConfiguration = TLSConfiguration.makeServerConfiguration(
      certificateChain: [.certificate(certificate)], privateKey: .privateKey(key))
    let serverTLS = try NIOSSLContext(configuration: serverConfiguration)
    var clientConfiguration = TLSConfiguration.makeClientConfiguration()
    clientConfiguration.trustRoots = .certificates([certificate])
    let clientTLS = try NIOSSLContext(configuration: clientConfiguration)
    let senderAddress = try EmailAddress("sender@example.com")
    let recipient = try EmailAddress("person@example.com")
    let credentials = SMTPConfiguration.Credentials(username: "user", password: "secret")

    for security in [SMTPConfiguration.Security.startTLS, .implicitTLS] {
      let implicit: Bool
      if case .implicitTLS = security { implicit = true } else { implicit = false }
      let server = try await SMTPTestServer(credentials: credentials, tlsContext: serverTLS, implicitTLS: implicit)
      let configuration = SMTPConfiguration(host: "localhost", port: server.port, security: security,
        credentials: credentials, defaultSender: senderAddress, timeout: .seconds(2))
      let sender = try SMTPEmailSender(configuration: configuration, clientTLSContext: clientTLS)
      let message = try MailMessage(from: senderAddress, to: recipient, subject: "TLS test", text: "Hello", html: "<p>Hello</p>")
      try await sender.send(message)
      try await sender.shutdown()
      try await server.shutdown()
    }
  }

  @Test func responseTimeoutAndRelayRejectionAreRecoverable() async throws {
    let address = try EmailAddress("sender@example.com")
    let recipient = try EmailAddress("person@example.com")
    let message = try MailMessage(from: address, to: recipient, subject: "Test", text: "Hello", html: "<p>Hello</p>")

    let quietServer = try await SMTPTestServer(credentials: nil, greeting: nil)
    let timeoutSender = try SMTPEmailSender(configuration: .init(host: "127.0.0.1", port: quietServer.port,
      security: .plain, defaultSender: address, timeout: .milliseconds(100)))
    await #expect(throws: SMTPError.timedOut) { try await timeoutSender.send(message) }
    try await timeoutSender.shutdown()
    try await quietServer.shutdown()

    let rejectingServer = try await SMTPTestServer(credentials: nil, rejectRecipient: true)
    let rejectingSender = try SMTPEmailSender(configuration: .init(host: "127.0.0.1", port: rejectingServer.port,
      security: .plain, defaultSender: address))
    await #expect(throws: SMTPError.rejected(550, "mailbox unavailable")) { try await rejectingSender.send(message) }
    try await rejectingSender.shutdown()
    try await rejectingServer.shutdown()
  }

  @Test func ambiguousDeliveryIsNeverRetried() async throws {
    let address = try EmailAddress("sender@example.com")
    let recipient = try EmailAddress("person@example.com")
    let relay = try await SMTPTestServer(credentials: nil, dropAfterAcceptingData: true)
    let sender = try SMTPEmailSender(configuration: .init(host: "127.0.0.1", port: relay.port,
      security: .plain, defaultSender: address, timeout: .milliseconds(500)))
    let mail = Mail(from: address, transport: sender)

    await #expect(throws: MailDeliveryFailure.self) {
      try await mail.send(to: recipient, subject: "Contact", text: "Please reply")
    }
    #expect(relay.acceptedMessageCount() == 1)

    try await sender.shutdown()
    try await relay.shutdown()
  }
}

private final class SMTPTestServer: @unchecked Sendable {
  let port: Int
  private let group: MultiThreadedEventLoopGroup
  private let channel: Channel
  private let acceptedMessages: LockedCounter

  init(credentials: SMTPConfiguration.Credentials?, greeting: String? = "220 localhost ready",
    tlsContext: NIOSSLContext? = nil, implicitTLS: Bool = false, rejectRecipient: Bool = false,
    dropAfterAcceptingData: Bool = false)
    async throws
  {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let acceptedMessages = LockedCounter()
    self.group = group
    self.acceptedMessages = acceptedMessages
    self.channel = try await ServerBootstrap(group: group)
      .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
      .childChannelInitializer { channel in
        channel.eventLoop.makeCompletedFuture {
          if implicitTLS, let tlsContext {
            try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tlsContext))
          }
          try channel.pipeline.syncOperations.addHandler(ByteToMessageHandler(TestLineCodec()))
          try channel.pipeline.syncOperations.addHandler(MessageToByteHandler(TestLineCodec()))
          try channel.pipeline.syncOperations.addHandler(
            SMTPTestHandler(credentials: credentials, greeting: greeting, tlsContext: tlsContext,
              rejectRecipient: rejectRecipient, acceptedMessages: acceptedMessages,
              dropAfterAcceptingData: dropAfterAcceptingData))
        }
      }
      .bind(host: "127.0.0.1", port: 0).get()
    self.port = try #require(channel.localAddress?.port)
  }

  func shutdown() async throws {
    try await channel.close().get()
    try await group.shutdownGracefully()
  }

  func acceptedMessageCount() -> Int { acceptedMessages.value }
}

private final class SMTPTestHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = String
  typealias OutboundOut = String

  private let authentication: String?
  private let tlsContext: NIOSSLContext?
  private let rejectRecipient: Bool
  private let acceptedMessages: LockedCounter
  private let dropAfterAcceptingData: Bool
  private var authenticated = false
  private var receivingData = false
  private let greeting: String?

  init(credentials: SMTPConfiguration.Credentials?, greeting: String?, tlsContext: NIOSSLContext?,
    rejectRecipient: Bool, acceptedMessages: LockedCounter, dropAfterAcceptingData: Bool) {
    self.greeting = greeting
    self.tlsContext = tlsContext
    self.rejectRecipient = rejectRecipient
    self.acceptedMessages = acceptedMessages
    self.dropAfterAcceptingData = dropAfterAcceptingData
    self.authentication = credentials.map {
      "AUTH PLAIN \(Data("\0\($0.username)\0\($0.password)".utf8).base64EncodedString())"
    }
  }

  func channelActive(context: ChannelHandlerContext) {
    if let greeting { context.writeAndFlush(wrapOutboundOut(greeting), promise: nil) }
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let line = unwrapInboundIn(data)
    if receivingData {
      if line == "." {
        receivingData = false
        acceptedMessages.increment()
        if dropAfterAcceptingData {
          context.close(promise: nil)
          return
        }
        context.writeAndFlush(wrapOutboundOut("250 queued"), promise: nil)
      }
      return
    }
    switch line {
    case _ where line.hasPrefix("EHLO "):
      context.write(wrapOutboundOut("250-localhost"), promise: nil)
      if tlsContext != nil { context.write(wrapOutboundOut("250-STARTTLS"), promise: nil) }
      context.writeAndFlush(wrapOutboundOut("250 AUTH PLAIN"), promise: nil)
    case "STARTTLS" where tlsContext != nil:
      context.writeAndFlush(wrapOutboundOut("220 begin TLS"), promise: nil)
      let channel = context.channel
      let tlsContext = tlsContext!
      context.eventLoop.execute {
        do { try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tlsContext), position: .first) }
        catch { channel.close(promise: nil) }
      }
    case authentication:
      authenticated = true
      context.writeAndFlush(wrapOutboundOut("235 authenticated"), promise: nil)
    case _ where line.hasPrefix("MAIL FROM:"):
      let allowed = authentication == nil || authenticated
      context.writeAndFlush(
        wrapOutboundOut(allowed ? "250 sender ok" : "530 auth required"), promise: nil)
    case _ where line.hasPrefix("RCPT TO:"):
      context.writeAndFlush(wrapOutboundOut(rejectRecipient ? "550 mailbox unavailable" : "250 recipient ok"), promise: nil)
    case "DATA":
      receivingData = true
      context.writeAndFlush(wrapOutboundOut("354 end with dot"), promise: nil)
    case "QUIT":
      context.writeAndFlush(wrapOutboundOut("221 bye"), promise: nil)
    default:
      context.writeAndFlush(wrapOutboundOut("500 unexpected"), promise: nil)
    }
  }
}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.lock(); defer { lock.unlock() }; return count }
  func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
}

private final class TestLineCodec: ByteToMessageDecoder, MessageToByteEncoder, Sendable {
  typealias InboundIn = ByteBuffer
  typealias InboundOut = String
  typealias OutboundIn = String
  typealias OutboundOut = ByteBuffer

  func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
    guard let newline = buffer.readableBytesView.firstIndex(of: UInt8(ascii: "\n")) else {
      return .needMoreData
    }
    let length = buffer.readableBytesView.distance(
      from: buffer.readableBytesView.startIndex, to: newline)
    guard var line = buffer.readString(length: length) else { return .needMoreData }
    buffer.moveReaderIndex(forwardBy: 1)
    if line.last == "\r" { line.removeLast() }
    context.fireChannelRead(wrapInboundOut(line))
    return .continue
  }

  func encode(data: String, out: inout ByteBuffer) throws {
    out.writeString(data)
    out.writeString("\r\n")
  }
}
