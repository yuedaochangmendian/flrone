part of 'list.dart';

/// Marks the section a page opens on, which keeps a header's room above its
/// card even untitled, as iOS sizes a grouped list's first section either way.
class _LeadSection extends InheritedWidget {
  const _LeadSection({required this.lead, required super.child});

  final bool lead;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LeadSection>()?.lead ?? false;

  @override
  bool updateShouldNotify(_LeadSection oldWidget) => oldWidget.lead != lead;
}

double _sectionsTop(BuildContext context) =>
    math.max(0, context.contentTopPadding - listHeaderPaddingOf(context).top);

List<Widget> _leading(List<Widget> children) => [
  for (final (index, child) in children.indexed)
    _LeadSection(lead: index == 0, child: child),
];

/// A page of sections under a bar, whose first card lands at one place below
/// the bar on every page; [banner] stands above them, outside that place.
class SectionsView extends StatelessWidget {
  const SectionsView({
    super.key,
    this.banner,
    required List<Widget> this.children,
    this.bottom = 16,
    this.shrinkWrap = false,
    this.controller,
  }) : itemCount = null,
       itemBuilder = null;

  const SectionsView.builder({
    super.key,
    required int this.itemCount,
    required IndexedWidgetBuilder this.itemBuilder,
    this.bottom = 16,
    this.controller,
  }) : banner = null,
       children = null,
       shrinkWrap = false;

  final Widget? banner;
  final List<Widget>? children;
  final int? itemCount;
  final IndexedWidgetBuilder? itemBuilder;

  final double bottom;
  final bool shrinkWrap;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final padding = context.listInsets.page(
      top: _sectionsTop(context),
      bottom: bottom + context.bottomInset,
    );
    if (itemBuilder case final itemBuilder?) {
      return PrismListView(
        controller: controller,
        padding: padding,
        itemCount: itemCount!,
        itemBuilder: (context, index) =>
            _LeadSection(lead: index == 0, child: itemBuilder(context, index)),
      );
    }
    return ListView(
      controller: controller,
      shrinkWrap: shrinkWrap,
      padding: padding,
      children: [?banner, ..._leading(children!)],
    );
  }
}

/// [SectionsView] as slivers, with [banner] pinned above them.
class SliverSections extends StatelessWidget {
  const SliverSections({
    super.key,
    this.banner,
    required this.slivers,
    this.padded = true,
    this.bottom,
  });

  final Widget? banner;
  final List<Widget> slivers;

  final bool padded;

  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final top = _sectionsTop(context);
    final insets = context.listInsets.page(
      bottom: bottom == null ? 0 : bottom! + context.bottomInset,
    );
    final sections = SliverPadding(
      padding: (padded ? insets : EdgeInsets.only(bottom: insets.bottom))
          .copyWith(top: this.banner == null ? top : 0),
      sliver: SliverMainAxisGroup(slivers: _leading(slivers)),
    );
    final banner = this.banner;
    if (banner == null) {
      return sections;
    }
    return SliverMainAxisGroup(
      slivers: [
        PinnedHeaderSliver(
          child: Padding(
            padding: context.listInsets.page(top: top),
            child: banner,
          ),
        ),
        sections,
      ],
    );
  }
}

/// Sections one widget lays out together, the first of them maybe a page's.
class SectionColumn extends StatelessWidget {
  const SectionColumn({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final lead = _LeadSection.of(context);
    return Column(
      children: [
        for (final (index, child) in children.indexed)
          _LeadSection(lead: lead && index == 0, child: child),
      ],
    );
  }
}
