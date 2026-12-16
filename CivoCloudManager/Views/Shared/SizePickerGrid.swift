import SwiftUI

struct SizePickerGrid: View {
    let sizes: [CivoSize]
    @Binding var selectedSize: String
    var filterPrefix: String? = nil // e.g. "Kubernetes", "Instance", "Database"

    private var applicableSizes: [CivoSize] {
        guard let prefix = filterPrefix else { return sizes.filter { $0.selectable != false } }
        return sizes.filter { $0.isOffered(for: prefix) }
    }

    private var sizeTypes: [String] {
        let types = Set(applicableSizes.compactMap(\.type))
        let order = ["Standard", "Performance", "CPU-Optimized", "CPU Optimized", "RAM-Optimized", "RAM Optimized", "GPU", "Instance", "Kubernetes", "Database"]
        return types.sorted { a, b in
            let ai = order.firstIndex(where: { a.localizedCaseInsensitiveContains($0) }) ?? 99
            let bi = order.firstIndex(where: { b.localizedCaseInsensitiveContains($0) }) ?? 99
            return ai < bi
        }
    }

    @State private var selectedType: String?

    private var activeType: String {
        selectedType ?? sizeTypes.first ?? ""
    }

    /// Sizes without a `type`, as in the documented payload, cannot be grouped and stay in every tab.
    private var filteredSizes: [CivoSize] {
        applicableSizes.filter { $0.type == nil || $0.type == activeType }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sizeTypes.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(sizeTypes, id: \.self) { type in
                            Button {
                                selectedType = type
                            } label: {
                                Text(type)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(activeType == type ? Color.accentColor : Color.secondary.opacity(0.15))
                                    .foregroundStyle(activeType == type ? .white : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 10)]

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(filteredSizes) { size in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(size.niceName ?? size.displayName)
                            .font(.caption.bold())
                            .lineLimit(1)
                        SizeCard(size: size, isSelected: selectedSize == size.name)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AccessibilityID.size(size.name))
                    .onTapGesture {
                        selectedSize = size.name
                    }
                }
            }
        }
    }
}

private struct SizeCard: View {
    let size: CivoSize
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Specs row
            HStack(spacing: 12) {
                specChip(String(localized: "\(size.effectiveCpu ?? 0) vCPU"))
                specChip(ramDisplay)
                specChip(String(localized: "\(size.effectiveDisk ?? 0) GB NVMe"))
            }

            // Price
            if let rate = CivoCharge.hourlyRate(forSize: size.name) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(rate, format: CivoCharge.hourlyPriceFormat)
                        .font(.system(.title3, design: .rounded).bold())
                        .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    Text("per hr")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Text("~\((rate * CivoCharge.hoursPerMonth).formatted(CivoCharge.monthlyPriceFormat))/mo")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.15), lineWidth: isSelected ? 2 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private var ramDisplay: String {
        guard let ram = size.effectiveRam else { return "0" }
        return ram >= 1024 ? String(localized: "\(ram / 1024) GB RAM") : String(localized: "\(ram) MB RAM")
    }

    private func specChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
    }
}
