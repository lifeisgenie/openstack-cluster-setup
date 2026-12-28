import SwiftUI

struct Choice: Identifiable, Hashable {
    var id: String
    var title: String
    var detail = ""
    var badge = ""

    /// 띄어쓰기로 나눈 단어가 이름, 설명, 포맷 어딘가에 모두 있으면 일치
    func matches(_ query: String) -> Bool {
        let text = "\(title) \(detail) \(badge) \(id)"
        return query.split(separator: " ").allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
            .background(text == "iso" ? Color.orange.opacity(0.25) : Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// 검색할 수 있는 선택 상자
struct SearchPicker: View {
    let label: String
    @Binding var selection: String?
    let choices: [Choice]
    /// 선택하지 않아도 되는 항목이면 그 이름 (예: "자동")
    var none: String?
    @State private var open = false

    var body: some View {
        let current = choices.first { $0.id == selection }
        LabeledContent(label) {
            Button { open = true } label: {
                HStack(spacing: 6) {
                    if let b = current?.badge, !b.isEmpty { Badge(text: b) }
                    Text(current?.title ?? none ?? "선택하세요").lineLimit(1).truncationMode(.middle)
                    if let d = current?.detail, !d.isEmpty { Text(d).foregroundStyle(.secondary).lineLimit(1) }
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("\(label): \(current?.title ?? none ?? "선택 안 함")")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                SearchList(label: label, selection: $selection, choices: choices, none: none) { open = false }
            }
        }
    }
}

struct SearchList: View {
    let label: String
    @Binding var selection: String?
    let choices: [Choice]
    let none: String?
    @State var query = ""
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let found = choices.filter { $0.matches(query) }
        VStack(spacing: 0) {
            TextField("\(label) 검색", text: $query)
                .textFieldStyle(.roundedBorder).focused($focused).padding(10)
                .onSubmit { if let f = found.first, !query.isEmpty { pick(f.id) } }
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let none, query.isEmpty { row(Choice(id: "", title: none), selected: selection == nil) { pick(nil) } }
                    ForEach(found) { c in row(c, selected: c.id == selection) { pick(c.id) } }
                    if found.isEmpty { Text(choices.isEmpty ? "서버에 등록된 항목이 없습니다." : "검색 결과가 없습니다.").foregroundStyle(.secondary).padding(20) }
                }.padding(6)
            }
        }
        .frame(width: 440, height: 340)
        .onAppear { focused = true }
    }

    private func pick(_ id: String?) { selection = id; close() }

    private func row(_ c: Choice, selected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").opacity(selected ? 1 : 0).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.title)
                    if !c.detail.isEmpty { Text(c.detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if !c.badge.isEmpty { Badge(text: c.badge) }
            }.padding(.vertical, 5).padding(.horizontal, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
