import SwiftUI

struct DiskView: View {
    let model: AppModel

    var body: some View {
        let unavailable = DiskCleanup.unavailable(in: model.devices)
        Card {
            Header("Disk Usage")
            LabeledContent("All simulators") {
                Text(verbatim: DiskCleanup.format(DiskCleanup.totalSize(of: model.devices)))
            }
            LabeledContent("Unavailable (\(unavailable.count))") {
                Text(verbatim: DiskCleanup.format(DiskCleanup.totalSize(of: unavailable)))
            }
            Button("Delete Unavailable…", systemImage: "trash") { model.requestDeleteUnavailable() }
                .buttonStyle(TileButtonStyle())
                .disabled(unavailable.isEmpty)
            Header("Simulators")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(DiskCleanup.largestFirst(model.devices)) { device in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: device.name).lineLimit(1)
                                Text(verbatim: device.runtimeName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(verbatim: DiskCleanup.format(device.diskSize))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Button("Delete Simulator…", systemImage: "trash") { model.requestDelete(device) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .disabled(!DiskCleanup.canDelete(device))
                                .help(DiskCleanup.canDelete(device) ? "Delete Simulator…" : "Shut it down to delete it")
                        }
                    }
                }
            }
            .frame(height: 220)
        }
    }
}
