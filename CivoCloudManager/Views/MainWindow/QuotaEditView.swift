import SwiftUI

struct QuotaEditView: View {
    @Bindable var vm: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Request a quota increase")
                .font(.title2)
            Text("Civo handles quota requests in its dashboard. Sign in to the same account there and select Request quota increase. This app has not submitted a request.")
                .foregroundStyle(.secondary)
            Link("Open Civo quota dashboard", destination: URL(string: "https://dashboard.civo.com/quota")!)
            Button("Done") { vm.isEditingQuota = false }
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(width: 440)
    }
}
