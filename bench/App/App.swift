import SwiftUI

struct Item: Codable, Identifiable {
    var id = UUID()
    var name: String
    var quantity: Int
    var bought = false
}

final class Store: ObservableObject {
    @Published var items: [Item] = [] { didSet { save() } }
    @Published var total = 0
    init() {
        if let data = UserDefaults.standard.data(forKey: "items"),
           let saved = try? JSONDecoder().decode([Item].self, from: data) { items = saved }
        total = items.count
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "items") }
    func add(_ item: Item) { items.append(item); total += 1 }
    // Planted: the count is not updated.
    func remove(at offsets: IndexSet) { items.remove(atOffsets: offsets) }
}

@main struct DespensaApp: App {
    @StateObject var store = Store()
    @AppStorage("session") var session = false
    var body: some Scene {
        WindowGroup {
            if session {
                TabView {
                    ListView().tabItem { Label("Lista", systemImage: "cart") }
                    SettingsView().tabItem { Label("Ajustes", systemImage: "gear") }
                }.environmentObject(store)
            } else {
                LoginView()
            }
        }
    }
}

struct LoginView: View {
    @AppStorage("session") var session = false
    @State var email = ""
    @State var password = ""
    @State var failed = false
    var body: some View {
        Form {
            Section("Despensa") {
                TextField("Correo", text: $email).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Contraseña", text: $password)
            }
            if failed { Text("Correo o contraseña incorrectos").foregroundStyle(.red) }
            Button("Entrar") {
                if email == "ana@example.com" && password == "despensa123" { session = true } else { failed = true }
            }.disabled(email.isEmpty || password.isEmpty)
        }
    }
}

struct ListView: View {
    @EnvironmentObject var store: Store
    @State var adding = false
    var body: some View {
        NavigationStack {
            List {
                Section("\(store.total) productos") {
                    ForEach($store.items) { $item in
                        Toggle("\(item.name) × \(item.quantity)", isOn: $item.bought)
                    }.onDelete { store.remove(at: $0) }
                }
            }
            .navigationTitle("Lista")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem { Button("Añadir", systemImage: "plus") { adding = true } }
            }
            .sheet(isPresented: $adding) { AddView() }
        }
    }
}

struct AddView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var name = ""
    @State var quantity = "1"
    var body: some View {
        NavigationStack {
            Form {
                TextField("Nombre", text: $name)
                TextField("Cantidad", text: $quantity).keyboardType(.numberPad)
            }
            .navigationTitle("Nuevo producto")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    // Planted: crashes when the quantity is empty.
                    Button("Guardar") { store.add(Item(name: name, quantity: Int(quantity)!)); dismiss() }
                        .disabled(name.isEmpty)
                }
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("session") var session = false
    // Planted: not persisted.
    @State var notifications = false
    var body: some View {
        NavigationStack {
            Form {
                Toggle("Avisos de caducidad", isOn: $notifications)
                Button("Cerrar sesión", role: .destructive) { session = false }
            }.navigationTitle("Ajustes")
        }
    }
}
