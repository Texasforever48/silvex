// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct HomePage: View {
    @ObservedObject var store: Store
    private var playTitle: String {
        if store.installing { return store.setupProgress.title }
        if store.locked { return store.busy }
        if store.game == nil { return "Add a Game" }
        if store.integrated { return "Play" }
        if store.needsMetalUpdate || store.timingRequired || store.unfinishedEngine { return "Update and Play" }
        return store.needsEngine ? "Set Up and Play" : "Play"
    }
    private var actions:some View {
        HStack(spacing:14) {
            Button { store.launch() } label: {
                Label(tr(playTitle),systemImage:store.locked ? "hourglass" : store.game == nil ? "plus":"play.fill")
            }.buttonStyle(GlassStyle(blue:true,size:.large))
                .disabled(store.locked).keyboardShortcut(.return,modifiers:.command)
            if store.tracking || store.installing { StopButton(store:store) }
            if store.game != nil {
                Menu {
                    Button(tr("Rename…")) { store.rename() }
                    if store.game?.linked != true {
                        Button(tr("Locate…")) { store.locate() }
                        if let path = store.game?.path { Button(tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)]) } }
                    }
                    Divider()
                    if store.scene != nil { Button(tr("Remove This Picture")) { store.setScene(kept:false) } }
                    Button(tr("Game Settings…")) { store.page = .setup }
                } label: { Image(systemName:"ellipsis") }
                    .menuStyle(.button).buttonStyle(GlassStyle(size:.large,round:true)).menuIndicator(.hidden).disabled(store.locked).help(tr("Game options")).accessibilityLabel(tr("Game options"))
                if store.game?.supportsTuning != false {
                    Toggle(tr("Full screen"),isOn:Binding(get:{store.library.options.fullscreen == true},set:{store.library.options.fullscreen = $0}))
                        .toggleStyle(.switch).font(.system(size:14,weight:.medium)).padding(.leading,10).disabled(store.locked)
                }
            } else {
                if store.needsEngine {
                    Button(tr("Get the Engine")) { store.page = .setup }.buttonStyle(GlassStyle(size:.large)).disabled(store.locked)
                }
                Text(tr:store.needsEngine ? "You need both to play." : "Choose its folder or main .exe.").font(.system(size:14)).foregroundStyle(Color.soft).padding(.leading,6)
            }
        }
    }
    private func column<Content:View>(_ title:String,@ViewBuilder content:()->Content) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(tr:title).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.soft)
            content()
            Spacer(minLength:0)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var picture:some View {
        let config = store.library.graphics
        return column(store.library.automatic ? "Graphics, chosen for this Mac" : "Graphics") {
            Text(tr:store.profileLabel).font(.system(size:20,weight:.semibold)).lineLimit(1)
            if store.showsAutomaticPicture {
                Text(tr:"\(AutomaticPicture.output.name)  ·  \(AutomaticPicture.rate) FPS  ·  FG off").font(.system(size:12)).monospacedDigit().foregroundStyle(Color.soft)
            } else {
                Text(tr:"\(config.render) to \(config.output.name)" + (config.fg ? ", \(config.frames)x frames" : ", no made frames")).font(.system(size:12)).monospacedDigit().foregroundStyle(Color.soft).lineLimit(1)
            }
            Button(tr("Adjust")) { store.page = .graphics }.buttonStyle(.plain).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.accentBlue)
        }
    }
    private var session:some View {
        column(store.tracking ? "Now" : "Last session") {
            if store.tracking, let sample = store.sample {
                Text(tr:String(format:"%.0f FPS on screen",sample.total)).font(.system(size:20,weight:.semibold)).monospacedDigit()
                Text(tr:String(format:"%.0f rendered by the game",sample.real)).font(.system(size:12)).monospacedDigit().foregroundStyle(Color.soft)
                if let steady = store.steady {
                    if steady.memoryLow {
                        Button(tr("Memory is low. Close apps…")) { store.freeMemory() }.buttonStyle(.plain).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.accentBlue)
                    } else if steady.level > 0 {
                        Text(tr:"Lighter world, step \(steady.level) of \(SteadyPlay.highest)").font(.system(size:12)).foregroundStyle(Color.soft).lineLimit(1)
                    }
                }
            } else if store.tracking, let ahead = store.ahead {
                Text(tr:"\(Int(ahead.fraction * 100))%").font(.system(size:20,weight:.semibold)).monospacedDigit()
                Text(tr:"Getting shaders ready").font(.system(size:12)).foregroundStyle(Color.soft).lineLimit(1)
                ProgressView(value:ahead.fraction).progressViewStyle(.linear)
            } else if store.tracking {
                Text(tr:"Starting").font(.system(size:20,weight:.semibold))
                Text(tr:store.readyLabel).font(.system(size:12)).foregroundStyle(Color.soft).lineLimit(1)
            } else if let last = store.game?.lastPlay {
                Text(tr:String(format:"%.0f FPS on screen",last.shown)).font(.system(size:20,weight:.semibold)).monospacedDigit()
                Text(tr:last.date.formatted(.relative(presentation:.named).locale(store.language.dates)) + ", " + PlayLog.length(last.seconds)).font(.system(size:12)).foregroundStyle(Color.soft).lineLimit(1)
                if let total = store.game?.playTime { Text(tr:PlayLog.length(total) + " in all").font(.system(size:12)).foregroundStyle(Color.soft) }
            } else {
                Text(tr:"Not played yet").font(.system(size:20,weight:.semibold))
                Text(tr:"Your frame rate and play time show up here.").font(.system(size:12)).foregroundStyle(Color.soft)
            }
        }
    }
    private var ready:some View {
        column("Shaders") {
            if store.tracking, let tick = store.shaders.latest, tick.left > 0 {
                Text(tr:"\(tick.left.formatted()) left").font(.system(size:20,weight:.semibold)).monospacedDigit()
                ProgressView(value:store.shaders.fraction).progressViewStyle(.linear)
            } else {
                Text(tr:(store.cache?.files ?? 0) > 0 ? "\(store.cache!.files.formatted()) saved" : "None saved yet").font(.system(size:20,weight:.semibold)).monospacedDigit()
                Text(tr:(store.cache?.files ?? 0) > 0 ? "\(store.cache!.size) on this Mac" : "The first start builds them. It is slow once.").font(.system(size:12)).foregroundStyle(Color.soft)
            }
            Button(tr("Details")) { store.page = .shaders; store.scanCache() }.buttonStyle(.plain).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.accentBlue)
        }
    }
    private var deck:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:14) {
                ModePicker(store:store)
                Spacer(minLength:0)
                if store.needsAudioUpdate || store.needsSmoothUpdate || store.needsSteadyUpdate || store.needsPerformanceUpdate || store.outdated || store.engineUpdate != nil {
                    Button(tr("Update the Engine")) { store.page = .setup }.glassButton()
                }
            }
            HStack(alignment:.top,spacing:22) {
                picture
                Rectangle().fill(Color.paper.opacity(0.12)).frame(width:1)
                session
                Rectangle().fill(Color.paper.opacity(0.12)).frame(width:1)
                ready
            }.frame(height:92)
        }.padding(20).liquidGlass(26)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            Spacer()
            Text(tr:store.readyLabel).font(.system(size:15,weight:.medium)).foregroundStyle(store.scene == nil ? Color.soft : Color.paper).lineLimit(1)
            Text(verbatim:(store.game?.shownTitle ?? tr("Bring your own game")) + "\u{2009}")
                .font(.system(size:store.game == nil ? 48:92,weight:.bold)).tracking(-2.5).lineLimit(1).minimumScaleFactor(0.4)
            actions.padding(.top,14).padding(.bottom,26)
            deck
            LogPanel(store:store).padding(.top,12)
        }.shadow(color:.black.opacity(store.scene == nil ? 0:0.35),radius:14,y:2)
            .padding(.leading,30).padding(.trailing,24).padding(.bottom,20).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }
}

/// What the game or the setup says while it runs, and a copy for someone who helps.
struct LogPanel:View {
    @ObservedObject var store:Store
    @AppStorage("LogClosed") private var closed = false
    @LocalState private var copied = false
    private var lines:[String] { store.logLines }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                Button { closed.toggle() } label: {
                    HStack(spacing:9) {
                        Image(systemName:"chevron.right").font(.system(size:11,weight:.bold)).foregroundStyle(Color.soft).rotationEffect(.degrees(closed ? 0:90))
                        Text(tr:"Log").font(.system(size:14,weight:.semibold))
                        Text(tr:store.locked && !lines.isEmpty ? "Recording" : "Last session").font(.system(size:12)).foregroundStyle(Color.soft).opacity(lines.isEmpty ? 0:1)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(tr(closed ? "Show the log" : "Hide the log"))
                Spacer(minLength:12)
                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(store.isPreview ? lines.joined(separator:"\n") : store.log.short(),forType:.string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline:.now()+2) { copied = false }
                } label: { Label(tr(copied ? "Copied" : "Copy Log"),systemImage:copied ? "checkmark":"doc.on.doc") }
                    .glassButton().disabled(lines.isEmpty).help(tr("Copies the log for the Silvex group on Telegram. Your name, folders and the game's name are left out."))
            }
            if !closed {
                if lines.isEmpty {
                    Text(tr:"Nothing yet. The log fills by itself when you play.").font(.system(size:12)).foregroundStyle(Color.soft).frame(maxWidth:.infinity,minHeight:88,alignment:.topLeading)
                } else {
                    ScrollView {
                        Text(verbatim:lines.joined(separator:"\n")).font(.system(size:11,design:.monospaced)).foregroundStyle(Color.paper.opacity(0.82)).lineSpacing(2)
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    }.defaultScrollAnchor(.bottom).frame(height:88).environment(\.layoutDirection,.leftToRight)
                }
            }
        }.padding(.horizontal,20).padding(.vertical,12).liquidGlass(26)
    }
}

/// Ends a game or a setup that no longer answers.
struct StopButton:View {
    @ObservedObject var store:Store
    var body:some View {
        Button { store.stop() } label: { Image(systemName:"stop.fill") }
            .buttonStyle(GlassStyle(size:.large,round:true)).disabled(!store.stoppable).help(tr("Stop")).accessibilityLabel(tr("Stop"))
    }
}

/// Automatic, or one of the presets by hand.
struct ModePicker:View {
    @ObservedObject var store:Store
    private static func hint(_ id:Int) -> String {
        if id == 0 { return "Silvex picks what suits this Mac. Press 0." }
        if id == 40 { return "Aims at 40 frames a second on screen, with fewer pictures to make than 60" }
        let preset = Preset.find(id)
        return "\(preset.hint) Press \(preset.position)."
    }
    var body:some View {
        let selected = store.picked
        let names = store.picks.map { id in (id,id == 40 ? "Steady 40" : Preset.find(id).name) }
        return HStack(spacing:12) {
            GlassPicker(choices:[(0,"Automatic")] + names,
                        selected:Binding(get:{ selected },set:{ id in
                            if let id { store.pick(id) }
                        }),height:36,size:14,
                        hint:Self.hint)
                .disabled(store.locked || store.game?.supportsTuning == false)
            if selected == nil {
                // Left out where there is no room, rather than one letter under the other.
                ViewThatFits(in:.horizontal) {
                    Text(tr:"Your own").font(.system(size:13,weight:.medium)).foregroundStyle(Color.accentBlue).lineLimit(1).fixedSize()
                    Color.clear.frame(width:0,height:0)
                }
            }
        }
    }
}
