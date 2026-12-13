import SwiftUI
import FOCore

/// Visual builder for the folder structure: add main folders, add sub-folders inside any folder,
/// rename, reorder, delete, and choose what each folder receives. Suggestions are starting points.
struct StructureEditor: View {
    @Binding var structure: StructureTemplate
    @State private var selected: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    ForEach(StructureTemplate.suggestions, id: \.name) { t in Button(t.name) { structure = t.freshIDs() } }
                } label: { Label("اقتراحات جاهزة", systemImage: "sparkles") }.frame(width: 170)
                Button { structure.folders.append(FolderNode(nextName(in: structure.folders, base: "مجلد جديد"))) } label: { Label("مجلد رئيسي", systemImage: "folder.badge.plus") }
                Button { if let id = selected { mutate(id) { $0.children.append(FolderNode(nextName(in: $0.children, base: "مجلد فرعي"))) } } } label: { Label("مجلد فرعي داخل المحدد", systemImage: "folder.fill.badge.plus") }.disabled(selected == nil)
                Spacer()
            }
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(structure.folders.indices, id: \.self) { i in NodeRow(node: $structure.folders[i], siblings: $structure.folders, index: i, depth: 0, selected: $selected) }
                    }.padding(8)
                }
                .frame(minWidth: 380, minHeight: 260)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
                VStack(alignment: .leading, spacing: 6) {
                    Text("أين يذهب كل نوع؟").font(FO.heading)
                    ForEach(Slot.allCases) { s in
                        HStack(alignment: .top) {
                            Text(s.title).font(FO.small).frame(width: 150, alignment: .leading)
                            Text(structure.path(for: s)?.joined(separator: " / ") ?? "—").font(FO.small).foregroundStyle(structure.path(for: s) == nil ? .red : .secondary)
                        }
                    }
                    let problems = structure.validate()
                    if problems.isEmpty { Label("الهيكل سليم", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(FO.small) }
                    ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(FO.small) }
                }.frame(minWidth: 300)
            }
        }
    }

    func nextName(in list: [FolderNode], base: String) -> String {
        let n = list.count + 1
        return String(format: "%02d - %@", n, base)
    }

    func mutate(_ id: UUID, _ f: (inout FolderNode) -> Void) {
        func walk(_ ns: inout [FolderNode]) -> Bool {
            for i in ns.indices { if ns[i].id == id { f(&ns[i]); return true }; if walk(&ns[i].children) { return true } }
            return false
        }
        _ = walk(&structure.folders)
    }
}

struct NodeRow: View {
    @Binding var node: FolderNode
    @Binding var siblings: [FolderNode]
    let index: Int
    let depth: Int
    @Binding var selected: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Color.clear.frame(width: CGFloat(depth) * 18, height: 1)
                Image(systemName: node.children.isEmpty ? "folder" : "folder.fill").foregroundStyle(Brand.yellowDeep)
                TextField("", text: $node.name, prompt: Text("اسم المجلد")).labelsHidden().textFieldStyle(.plain).frame(minWidth: 190)
                ForEach(node.slots) { s in Text(s.title).font(FO.small).padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Brand.soft)) }
                Spacer(minLength: 4)
                Menu {
                    Section("ما يستقبله هذا المجلد") {
                        ForEach(Slot.allCases) { s in
                            Button { if node.slots.contains(s) { node.slots.removeAll { $0 == s } } else { node.slots.append(s) } } label: {
                                Label(s.title, systemImage: node.slots.contains(s) ? "checkmark.square" : "square")
                            }
                        }
                    }
                    Divider()
                    Button("مجلد فرعي هنا") { node.children.append(FolderNode(String(format: "%02d - مجلد فرعي", node.children.count + 1))) }
                    Button("تحريك لأعلى") { if index > 0 { siblings.swapAt(index, index - 1) } }.disabled(index == 0)
                    Button("تحريك لأسفل") { if index < siblings.count - 1 { siblings.swapAt(index, index + 1) } }.disabled(index >= siblings.count - 1)
                    Divider()
                    Button("حذف المجلد", role: .destructive) { siblings.remove(at: index); selected = nil }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 28)
            }
            .padding(.vertical, 3).padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected == node.id ? Brand.soft : .clear))
            .contentShape(Rectangle())
            .onTapGesture { selected = node.id }
            ForEach(node.children.indices, id: \.self) { j in
                NodeRow(node: $node.children[j], siblings: $node.children, index: j, depth: depth + 1, selected: $selected)
            }
        }
    }
}

/// Optional renaming with a template the user writes.
struct NamingEditor: View {
    @Binding var rule: NamingRule
    let example: String
    let values: [String: String]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("توحيد أسماء الملفات (اختياري)", isOn: $rule.enabled)
            HStack { Text("القالب"); TextField("", text: $rule.template).textFieldStyle(.roundedBorder).disabled(!rule.enabled) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(NamingRule.tokens, id: \.0) { t in Button(t.0) { rule.template += (rule.template.isEmpty ? "" : " - ") + t.0 }.help(t.1).disabled(!rule.enabled) } }
            }
            if let e = rule.validate() { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(FO.small) }
            else if rule.enabled {
                var r = rule
                let _ = r.enabled = true
                Text("مثال: \(example)  ←  \(r.render(name: example, values: values) ?? example)").font(FO.small).foregroundStyle(.secondary)
            }
        }
    }
}

extension StructureTemplate {
    /// Copy with new node IDs (so picking a suggestion twice never shares identities).
    func freshIDs() -> StructureTemplate {
        func f(_ ns: [FolderNode]) -> [FolderNode] { ns.map { var n = $0; n.id = UUID(); n.children = f(n.children); return n } }
        return StructureTemplate(name: name, folders: f(folders))
    }
}
