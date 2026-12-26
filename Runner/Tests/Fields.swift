import CoreGraphics

/// What the runner decides about fields, apart from XCTest so that `swift test` covers it too.
struct FieldIdentity: Equatable {
    let identifier: String
    /// Its label, else its placeholder: what a field without a label is known by.
    let name: String

    init(identifier: String, label: String, placeholder: String?) {
        self.identifier = identifier
        name = label.isEmpty ? placeholder ?? "" : label
    }

    /// Whether `other` can be this field made anew. One known by nothing could be any field.
    func isRemade(as other: FieldIdentity) -> Bool {
        self == other && !(identifier.isEmpty && name.isEmpty)
    }

    /// Whether return would go to the field typed in, which is at `frame` if it is still there,
    /// or to one made anew in its place. One still there but not `hittable` has something over
    /// it, whose own field may hold the focus on the very same spot: in doubt, no return.
    func takesReturn(at frame: CGRect?, hittable: Bool, focused: [(identity: FieldIdentity, frame: CGRect)]) -> Bool {
        if frame != nil, !hittable { return false }
        return focused.contains { holder in
            if let frame, frame.contains(CGPoint(x: holder.frame.midX, y: holder.frame.midY))
                || holder.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { return true }
            // With the field still there, focus elsewhere is on another, even if named alike.
            return frame == nil && isRemade(as: holder.identity)
        }
    }

    /// Whether emptying the field made it anew, and empty: the only one like it holds nothing.
    func isEmptied(among fields: [(identity: FieldIdentity, empty: Bool)]) -> Bool {
        let like = fields.filter { isRemade(as: $0.identity) }
        return like.count == 1 && like[0].empty
    }
}
