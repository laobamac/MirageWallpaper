//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct WorkshopSearchBar: View {
    @Bindable var workshopViewModel: WorkshopViewModel

    var body: some View {
        HStack(spacing: 10) {
            MirageSearchField(
                "搜索作品、作者或作品 ID...",
                text: $workshopViewModel.searchText,
                onSubmit: {
                    workshopViewModel.submitSearch()
                },
                onClear: {
                    workshopViewModel.currentPage = 1
                    workshopViewModel.search()
                }
            )

            HStack(spacing: 6) {
                Text("排序")
                Menu {
                    sortOption(.topRated)
                    sortOption(.trending, period: .year)
                    sortOption(.trending, period: .month)
                    sortOption(.trending, period: .week)
                    sortOption(.trending, period: .day)
                    sortOption(.lastUpdated)
                    sortOption(.recentlyReleased)
                    sortOption(.mostSubscribed)
                    if !workshopViewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Divider()
                        sortOption(.textRelevance)
                    }
                } label: {
                    Text(workshopViewModel.sortOrder.workshopLabel(
                        period: workshopViewModel.trendPeriod
                    ))
                    .lineLimit(1)
                }
                .fixedSize()
            }
        }
    }

    private func sortOption(
        _ order: WorkshopSortOrder,
        period: WorkshopTrendPeriod? = nil
    ) -> some View {
        let activePeriod = period ?? workshopViewModel.trendPeriod
        let isSelected = workshopViewModel.sortOrder == order
            && (period == nil || workshopViewModel.trendPeriod == period)
        return Button {
            workshopViewModel.selectWorkshopSort(order, period: period)
        } label: {
            HStack {
                Text(order.workshopLabel(period: activePeriod))
                if isSelected {
                    Image(systemName: "checkmark")
                }
            }
        }
    }
}
