import SwiftUI
import PencilKit

/// 图案库 + 手写签名库：选中的图案/签名以 PKDrawing 回调给调用方插入当前页。
struct StickerLibraryView: View {
    @EnvironmentObject var store: StickerStore
    @Environment(\.dismiss) private var dismiss
    /// 插入回调：drawing 为原始笔迹（图案为 220×220 坐标，签名为签名板坐标），调用方负责缩放定位。
    let onInsert: (PKDrawing, CGFloat) -> Void

    @State private var tab = 0
    @State private var showSignatureEditor = false
    @State private var renaming: StickerStore.Signature?
    @State private var renameText = ""
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text(String(localized: "常用图案")).tag(0)
                    Text(String(localized: "我的签名")).tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if tab == 0 {
                    presetGrid
                } else {
                    signatureList
                }
            }
            .navigationTitle(String(localized: "图案与签名"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "完成")) { dismiss() }
                }
            }
            .sheet(isPresented: $showSignatureEditor) {
                SignatureCreateView { name, drawing in
                    let sig = store.createSignature(name: name, drawing: drawing)
                    notice = String(format: String(localized: "已保存签名「%@」"), sig.name)
                }
            }
            .alert(String(localized: "提示"), isPresented: .init(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button(String(localized: "好"), role: .cancel) { notice = nil }
            } message: {
                Text(notice ?? "")
            }
            .alert(String(localized: "重命名签名"), isPresented: .init(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField(String(localized: "签名名称"), text: $renameText)
                Button(String(localized: "取消"), role: .cancel) { renaming = nil }
                Button(String(localized: "保存")) {
                    if let sig = renaming { store.rename(sig, to: renameText) }
                    renaming = nil
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var presetGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 14)], spacing: 14) {
                ForEach(StickerStore.PresetShape.allCases) { shape in
                    Button {
                        let d = StickerStore.presetDrawing(shape)
                        onInsert(d, 220)
                    } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.secondary.opacity(0.08))
                                if let img = StickerStore.thumbnail(
                                    StickerStore.presetDrawing(shape), max: 96
                                ) {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .padding(8)
                                }
                            }
                            .frame(height: 84)
                            Text(shape.name)
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private var signatureList: some View {
        List {
            Section {
                Button {
                    showSignatureEditor = true
                } label: {
                    Label(String(localized: "手写新签名"), systemImage: "signature")
                }
            }
            Section(String(localized: "已保存的签名")) {
                if store.signatures.isEmpty {
                    Text(String(localized: "还没有签名，点上方手写新签名"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(store.signatures) { sig in
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.08))
                            if let img = StickerStore.thumbnail(store.drawing(for: sig), max: 100) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .padding(4)
                            }
                        }
                        .frame(width: 90, height: 46)
                        Text(sig.name).font(.subheadline).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onInsert(store.drawing(for: sig), 220) }
                    .contextMenu {
                        Button {
                            renaming = sig
                            renameText = sig.name
                        } label: {
                            Label(String(localized: "重命名"), systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            store.delete(sig)
                        } label: {
                            Label(String(localized: "删除"), systemImage: "trash")
                        }
                    }
                }
                .onDelete { idx in
                    for i in idx { store.delete(store.signatures[i]) }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// 手写签名板：新建/编辑签名笔迹。
private struct SignatureCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var drawing = PKDrawing()
    @State private var notice: String?
    let onSave: (String, PKDrawing) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextField(String(localized: "给签名起个名称"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)

                SignatureCanvas(drawing: $drawing)
                    .frame(height: 240)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.secondary.opacity(0.3))
                    )
                    .padding(.horizontal)

                HStack {
                    Button(String(localized: "清空")) { drawing = PKDrawing() }
                    Spacer()
                    Text(String(localized: "在此处手写你的签名"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                Spacer()
            }
            .padding(.top)
            .navigationTitle(String(localized: "手写签名"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) {
                        guard !drawing.strokes.isEmpty else {
                            notice = String(localized: "请先手写签名")
                            return
                        }
                        onSave(name, drawing)
                        dismiss()
                    }
                }
            }
            .alert(String(localized: "提示"), isPresented: .init(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button(String(localized: "好"), role: .cancel) { notice = nil }
            } message: {
                Text(notice ?? "")
            }
        }
    }
}

/// PencilKit 画布的 SwiftUI 包装（签名专用）。
private struct SignatureCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if canvas.drawing != drawing { canvas.drawing = drawing }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let parent: SignatureCanvas
        init(_ parent: SignatureCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.drawing = canvasView.drawing
        }
    }
}
