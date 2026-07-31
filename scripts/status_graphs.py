"""Generate CR status distribution charts by CR-Year and by Department.

Both charts are rendered with the same layout, palette and labelling so they can
be placed side by side in a status deck.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt
import pandas as pd
from matplotlib.ticker import MaxNLocator

REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SOURCE = REPO_ROOT / "data" / "cr_tracker.csv"
DEFAULT_OUTPUT = REPO_ROOT / "output"

STATUS_COLUMN = "Status"
YEAR_COLUMN = "CR-Year"
DEPT_COLUMN = "Dept."

# Order runs from "done" to "not started" so stacks read consistently.
STATUS_ORDER = [
    "Delivered",
    "UAT",
    "WIP",
    "Pending at Azentio",
    "Pending at OICL",
    "Hold",
]

STATUS_COLORS = {
    "Delivered": "#2E7D32",
    "UAT": "#1565C0",
    "WIP": "#F9A825",
    "Pending at Azentio": "#6A1B9A",
    "Pending at OICL": "#EF6C00",
    "Hold": "#78909C",
}

ACCENT = "#8C1D2C"  # legend/title accent, matches the existing report styling
MIN_SEGMENT_LABEL = 4  # hide labels on slivers that cannot fit text


def load_data(source: Path) -> pd.DataFrame:
    """Read the tracker export and keep only real CR rows."""
    df = pd.read_csv(source, dtype=str)
    df = df.dropna(how="all")

    for column in (STATUS_COLUMN, YEAR_COLUMN, DEPT_COLUMN):
        df[column] = df[column].str.strip()

    df = df[df[STATUS_COLUMN].notna() & (df[STATUS_COLUMN] != "")]

    unknown = sorted(set(df[STATUS_COLUMN]) - set(STATUS_ORDER))
    if unknown:
        raise ValueError(f"Unmapped status values found: {unknown}")

    return df


def build_pivot(df: pd.DataFrame, group_column: str, label_formatter=None) -> pd.DataFrame:
    """Count CRs per group per status, ordered by total volume."""
    group = df[group_column].fillna("Not specified").replace("", "Not specified")
    if label_formatter is not None:
        group = group.map(label_formatter)

    pivot = pd.crosstab(group, df[STATUS_COLUMN])
    pivot = pivot.reindex(columns=STATUS_ORDER, fill_value=0)
    return pivot


def plot_status_chart(
    pivot: pd.DataFrame,
    title: str,
    subtitle: str,
    axis_label: str,
    legend_title: str,
    destination: Path,
    figsize: tuple[float, float],
) -> None:
    fig, ax = plt.subplots(figsize=figsize, dpi=150)
    fig.patch.set_facecolor("white")
    ax.set_facecolor("white")

    bottoms = [0.0] * len(pivot)
    for status in STATUS_ORDER:
        values = pivot[status].to_numpy()
        bars = ax.bar(
            pivot.index,
            values,
            bottom=bottoms,
            color=STATUS_COLORS[status],
            edgecolor="white",
            linewidth=0.6,
            width=0.62,
            label=status,
        )
        for bar, value in zip(bars, values):
            if value >= MIN_SEGMENT_LABEL:
                ax.text(
                    bar.get_x() + bar.get_width() / 2,
                    bar.get_y() + bar.get_height() / 2,
                    f"{value:,}",
                    ha="center",
                    va="center",
                    color="white",
                    fontsize=8.5,
                    fontweight="bold",
                )
        bottoms = [b + v for b, v in zip(bottoms, values)]

    totals = pivot.sum(axis=1)
    headroom = max(totals.max() * 0.02, 1)
    for x, total in enumerate(totals):
        ax.text(
            x,
            total + headroom,
            f"{total:,}",
            ha="center",
            va="bottom",
            fontsize=9.5,
            fontweight="bold",
            color="#212121",
        )

    ax.set_title(title, fontsize=15, fontweight="bold", color=ACCENT, pad=18, loc="left")
    ax.text(
        0,
        1.015,
        subtitle,
        transform=ax.transAxes,
        fontsize=9.5,
        color="#5F6368",
        va="bottom",
    )
    ax.set_xlabel(axis_label, fontsize=10.5, fontweight="bold", labelpad=10)
    ax.set_ylabel("No. of CRs", fontsize=10.5, fontweight="bold", labelpad=10)
    ax.set_ylim(0, totals.max() * 1.14)
    ax.yaxis.set_major_locator(MaxNLocator(nbins=8, integer=True))
    ax.grid(axis="y", color="#E0E0E0", linewidth=0.7)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        ax.spines[side].set_color("#BDBDBD")

    rotation = 30 if pivot.index.str.len().max() > 6 else 0
    ax.tick_params(axis="x", labelrotation=rotation, labelsize=9.5)
    if rotation:
        for label in ax.get_xticklabels():
            label.set_ha("right")
    ax.tick_params(axis="y", labelsize=9)

    legend = ax.legend(
        title=legend_title,
        loc="upper left",
        bbox_to_anchor=(1.01, 1.0),
        frameon=True,
        fontsize=9,
        title_fontsize=9.5,
    )
    legend.get_title().set_fontweight("bold")
    legend.get_title().set_color("white")
    legend.get_title().set_backgroundcolor(ACCENT)
    legend.get_frame().set_edgecolor("#BDBDBD")

    fig.text(
        0.01,
        0.01,
        f"Total CRs: {int(totals.sum()):,}",
        fontsize=8.5,
        color="#5F6368",
    )

    destination.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(destination, bbox_inches="tight", facecolor=fig.get_facecolor())
    plt.close(fig)


def with_grand_total(pivot: pd.DataFrame) -> pd.DataFrame:
    table = pivot.copy()
    table["Total"] = table.sum(axis=1)
    table.loc["Grand Total"] = table.sum()
    return table


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    df = load_data(args.source)

    year_pivot = build_pivot(df, YEAR_COLUMN, lambda value: f"CR-20{value}")
    year_pivot = year_pivot.sort_index()

    dept_pivot = build_pivot(df, DEPT_COLUMN)
    dept_pivot = dept_pivot.loc[dept_pivot.sum(axis=1).sort_values(ascending=False).index]

    plot_status_chart(
        year_pivot,
        title="CR Status by CR-Year",
        subtitle="Count of change requests in each status, split by the year the CR was raised",
        axis_label="CR-Year",
        legend_title="Status",
        destination=args.output / "status_by_cr_year.png",
        figsize=(10, 6),
    )

    plot_status_chart(
        dept_pivot,
        title="CR Status by Department",
        subtitle="Count of change requests in each status, split by the requesting department",
        axis_label="Department",
        legend_title="Status",
        destination=args.output / "status_by_department.png",
        figsize=(10, 6),
    )

    year_table = with_grand_total(year_pivot)
    dept_table = with_grand_total(dept_pivot)

    args.output.mkdir(parents=True, exist_ok=True)
    year_table.to_csv(args.output / "status_by_cr_year.csv")
    dept_table.to_csv(args.output / "status_by_department.csv")

    with pd.ExcelWriter(args.output / "cr_status_summary.xlsx") as writer:
        year_table.to_excel(writer, sheet_name="Status by CR-Year")
        dept_table.to_excel(writer, sheet_name="Status by Dept")

    print(f"Change requests analysed: {len(df):,}\n")
    print("Status by CR-Year\n")
    print(year_table.to_string())
    print("\nStatus by Department\n")
    print(dept_table.to_string())


if __name__ == "__main__":
    main()
