import 'package:flutter/material.dart';

import '../services/firebase_service.dart';
import '../theme.dart';
import '../widgets/responsive_search_field.dart';
import '../widgets/skeleton_loaders.dart';
import 'recipe_editor_page.dart';

enum _RecipeFilter { all, costed, missingCost, batch, linked }

class RecipeListPage extends StatefulWidget {
  const RecipeListPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<RecipeListPage> createState() => _RecipeListPageState();
}

class _RecipeListPageState extends State<RecipeListPage> {
  List<Map<String, dynamic>> _recipes = const [];
  List<Map<String, dynamic>> _menuItems = const [];
  bool _isLoading = true;
  bool _hasLoaded = false;
  String _query = '';
  _RecipeFilter _filter = _RecipeFilter.all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        FirebaseService.getRecipes(),
        FirebaseService.getMenuItems(),
      ]);
      if (!mounted) return;
      setState(() {
        _recipes = List<Map<String, dynamic>>.from(results[0]);
        _menuItems = List<Map<String, dynamic>>.from(results[1]);
        _isLoading = false;
        _hasLoaded = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error loading recipes: $e')),
      );
    }
  }

  String _menuName(String id) {
    for (final m in _menuItems) {
      if (m['id']?.toString() == id) {
        return (m['name'] ?? 'Menu item').toString();
      }
    }
    return 'Menu item';
  }

  List<String> _linkedIds(Map<String, dynamic> recipe) {
    return (recipe['linkedMenuItemIds'] as List?)
            ?.map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
  }

  bool _hasCost(Map<String, dynamic> recipe) {
    final cps = (recipe['costPerServing'] as num?)?.toDouble();
    return cps != null && cps > 0;
  }

  bool _isBatch(Map<String, dynamic> recipe) {
    return recipe['isBatchCooked'] == true ||
        (recipe['costingMode'] ?? '').toString() == 'byBatch';
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _query.trim().toLowerCase();
    return _recipes.where((r) {
      final name = (r['name'] ?? '').toString().toLowerCase();
      final desc = (r['description'] ?? '').toString().toLowerCase();
      final matchesQuery = q.isEmpty || name.contains(q) || desc.contains(q);
      if (!matchesQuery) return false;
      switch (_filter) {
        case _RecipeFilter.all:
          return true;
        case _RecipeFilter.costed:
          return _hasCost(r);
        case _RecipeFilter.missingCost:
          return !_hasCost(r);
        case _RecipeFilter.batch:
          return _isBatch(r);
        case _RecipeFilter.linked:
          return _linkedIds(r).isNotEmpty;
      }
    }).toList();
  }

  Future<void> _openEditor([Map<String, dynamic>? recipe]) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => RecipeEditorPage(recipe: recipe)),
    );
    if (mounted) _load();
  }

  Future<void> _deleteRecipe(Map<String, dynamic> recipe) async {
    final id = recipe['id']?.toString();
    if (id == null || id.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete recipe?'),
        content: Text(
            'Delete "${recipe['name'] ?? 'this recipe'}"? Linked menu items will keep their current costing values until updated.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await FirebaseService.deleteRecipe(id);
      if (mounted) _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to delete recipe: $e')),
      );
    }
  }

  Future<void> _cookBatch(Map<String, dynamic> recipe) async {
    final recipeId = (recipe['id'] ?? '').toString();
    if (recipeId.isEmpty) return;
    final estimated =
        ((recipe['estimatedServingsPerBatch'] ?? recipe['baseServings'] ?? 1)
                    as num?)
                ?.toDouble() ??
            1.0;
    final controller = TextEditingController(
        text: estimated.toStringAsFixed(estimated % 1 == 0 ? 0 : 2));
    final confirmed = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Cook ${(recipe['name'] ?? 'batch').toString()}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                'Estimated servings per batch: ${estimated.toStringAsFixed(estimated % 1 == 0 ? 0 : 2)}',
                style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Actual servings produced',
                helperText: 'Ingredient deduction scales to this amount.',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(controller.text.trim());
              if (v == null || v <= 0) return;
              Navigator.pop(ctx, v);
            },
            child: const Text('Cook batch'),
          ),
        ],
      ),
    );
    if (confirmed == null) return;
    try {
      final res = await FirebaseService.cookRecipeBatch(
          recipeId: recipeId, servingsProduced: confirmed);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Cooked ${confirmed.toStringAsFixed(confirmed % 1 == 0 ? 0 : 2)} servings. Prepared stock: ${((res['outputAfter'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)}'),
      ));
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Cook failed: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _isLoading && !_hasLoaded
        ? const SkeletonRecipeList()
        : RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                widget.embedded ? 12 : 16,
                16,
                widget.embedded ? 96 : 24,
              ),
              children: [
                if (_isLoading) const LinearProgressIndicator(minHeight: 2),
                _buildHero(context),
                const SizedBox(height: 14),
                _buildControls(context),
                const SizedBox(height: 14),
                _buildResults(context),
              ],
            ),
          );

    if (widget.embedded) return body;
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('Recipes'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add),
        label: const Text('Add Recipe'),
      ),
      body: body,
    );
  }

  Widget _buildHero(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = _recipes.length;
    final withCost = _recipes.where(_hasCost).length;
    final linked = _recipes.where((r) => _linkedIds(r).isNotEmpty).length;
    final batch = _recipes.where(_isBatch).length;
    final missing = total - withCost;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppTheme.primary.withValues(alpha: 0.14),
            scheme.primaryContainer.withValues(alpha: 0.40),
            scheme.surface,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(Icons.menu_book_rounded,
                    color: AppTheme.primary, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recipe Costing',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Build per-serving recipes, track ingredient cost, and link them to menu items.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (!widget.embedded)
                FilledButton.icon(
                  onPressed: () => _openEditor(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('New recipe'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(builder: (context, constraints) {
            final wide = constraints.maxWidth >= 680;
            final cards = [
              _SummaryCard(
                label: 'Total recipes',
                value: '$total',
                icon: Icons.restaurant_menu_outlined,
                color: AppTheme.primary,
              ),
              _SummaryCard(
                label: 'Costed',
                value: '$withCost',
                icon: Icons.check_circle_outline,
                color: AppTheme.success,
              ),
              _SummaryCard(
                label: 'Missing cost',
                value: '$missing',
                icon: Icons.error_outline,
                color: missing > 0 ? AppTheme.warning : scheme.outline,
              ),
              _SummaryCard(
                label: 'Batch / Linked',
                value: '$batch / $linked',
                icon: Icons.link_outlined,
                color: AppTheme.sageCyan,
              ),
            ];
            if (wide) {
              return Row(
                children: [
                  for (int i = 0; i < cards.length; i++) ...[
                    Expanded(child: cards[i]),
                    if (i != cards.length - 1) const SizedBox(width: 10),
                  ],
                ],
              );
            }
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: cards
                  .map((c) => SizedBox(
                        width: (constraints.maxWidth - 10) / 2,
                        child: c,
                      ))
                  .toList(),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildControls(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ResponsiveSearchField(
          tooltip: 'Search recipes',
          fieldBuilder: (fieldContext, {required bool autofocus}) => TextField(
            autofocus: autofocus,
            onChanged: (v) => setState(() => _query = v),
            decoration: InputDecoration(
              hintText: 'Search by recipe name or description...',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              filled: true,
              fillColor: Theme.of(fieldContext).colorScheme.surface,
            ),
          ),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final f in _RecipeFilter.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(_filterLabel(f)),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                    selectedColor: scheme.primaryContainer,
                    labelStyle: TextStyle(
                      fontWeight:
                          _filter == f ? FontWeight.w700 : FontWeight.w500,
                      fontSize: 12,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  String _filterLabel(_RecipeFilter f) {
    switch (f) {
      case _RecipeFilter.all:
        return 'All';
      case _RecipeFilter.costed:
        return 'Costed';
      case _RecipeFilter.missingCost:
        return 'Missing cost';
      case _RecipeFilter.batch:
        return 'Batch';
      case _RecipeFilter.linked:
        return 'Linked to menu';
    }
  }

  Widget _buildResults(BuildContext context) {
    final filtered = _filtered;
    if (_recipes.isEmpty) {
      return _EmptyRecipes(onAdd: () => _openEditor());
    }
    if (filtered.isEmpty) {
      return _NoResults(
        query: _query,
        onClear: () => setState(() {
          _query = '';
          _filter = _RecipeFilter.all;
        }),
      );
    }

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final crossAxisCount = width >= 1100
          ? 3
          : width >= 700
              ? 2
              : 1;
      const spacing = 12.0;
      final cardWidth =
          (width - (spacing * (crossAxisCount - 1))) / crossAxisCount;
      return Wrap(
        spacing: spacing,
        runSpacing: spacing,
        children: [
          for (final r in filtered)
            SizedBox(
              width: cardWidth,
              child: _RecipeCard(
                recipe: r,
                menuName: _menuName,
                isBatch: _isBatch(r),
                linkedIds: _linkedIds(r),
                hasCost: _hasCost(r),
                onTap: () => _openEditor(r),
                onDelete: () => _deleteRecipe(r),
                onCook: () => _cookBatch(r),
              ),
            ),
        ],
      );
    });
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.82),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                    height: 1.0,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RecipeCard extends StatelessWidget {
  const _RecipeCard({
    required this.recipe,
    required this.menuName,
    required this.isBatch,
    required this.linkedIds,
    required this.hasCost,
    required this.onTap,
    required this.onDelete,
    required this.onCook,
  });

  final Map<String, dynamic> recipe;
  final String Function(String) menuName;
  final bool isBatch;
  final List<String> linkedIds;
  final bool hasCost;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onCook;

  String _qty(double value) {
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    final s = value.toStringAsFixed(2);
    return s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = (recipe['name'] ?? 'Unnamed Recipe').toString();
    final description = (recipe['description'] ?? '').toString().trim();
    final cps = (recipe['costPerServing'] as num?)?.toDouble();
    final ingredients = (recipe['ingredients'] as List?)?.length ?? 0;
    final estServings =
        (recipe['estimatedServingsPerBatch'] as num?)?.toDouble();
    final statusColor = hasCost ? AppTheme.success : AppTheme.warning;
    final statusLabel = hasCost ? 'Costed' : 'Missing cost';

    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: scheme.outlineVariant),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.02),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      isBatch
                          ? Icons.soup_kitchen_outlined
                          : Icons.receipt_long_outlined,
                      color: statusColor,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _Badge(
                              label: statusLabel,
                              color: statusColor,
                              icon: hasCost
                                  ? Icons.check_circle
                                  : Icons.edit_note,
                            ),
                            _Badge(
                              label: isBatch ? 'Batch' : 'Per serving',
                              color: isBatch
                                  ? AppTheme.sageCyan
                                  : AppTheme.primary,
                              icon: isBatch
                                  ? Icons.layers_outlined
                                  : Icons.restaurant,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Recipe actions',
                    onSelected: (value) {
                      if (value == 'cook') onCook();
                      if (value == 'delete') onDelete();
                    },
                    itemBuilder: (context) => [
                      if (isBatch)
                        const PopupMenuItem(
                          value: 'cook',
                          child: Row(
                            children: [
                              Icon(Icons.soup_kitchen_outlined, size: 18),
                              SizedBox(width: 10),
                              Text('Cook batch'),
                            ],
                          ),
                        ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline, size: 18),
                            SizedBox(width: 10),
                            Text('Delete'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (description.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.7),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _Metric(
                        label: 'Cost / serving',
                        value:
                            cps != null ? '₱${cps.toStringAsFixed(2)}' : 'Not set',
                        valueColor:
                            hasCost ? AppTheme.success : scheme.onSurfaceVariant,
                      ),
                    ),
                    Container(width: 1, height: 34, color: scheme.outlineVariant),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: _Metric(
                          label: 'Ingredients',
                          value: '$ingredients',
                          valueColor: scheme.onSurface,
                        ),
                      ),
                    ),
                    Container(width: 1, height: 34, color: scheme.outlineVariant),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: _Metric(
                          label: isBatch ? 'Est. / batch' : 'Linked menus',
                          value: isBatch
                              ? (estServings != null ? _qty(estServings) : '-')
                              : '${linkedIds.length}',
                          valueColor: scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.link_outlined,
                      size: 15, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      linkedIds.isEmpty
                          ? 'Not linked to a menu item'
                          : '${linkedIds.length} linked menu item${linkedIds.length == 1 ? '' : 's'}',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (isBatch)
                    TextButton.icon(
                      onPressed: onCook,
                      icon: const Icon(Icons.soup_kitchen_outlined, size: 16),
                      label: const Text('Cook'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                    ),
                ],
              ),
              if (linkedIds.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ...linkedIds.take(3).map((id) => Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 5),
                          decoration: BoxDecoration(
                            color:
                                scheme.primaryContainer.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            menuName(id),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                        )),
                    if (linkedIds.length > 3)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '+${linkedIds.length - 3} more',
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color, required this.icon});
  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: valueColor,
          ),
        ),
      ],
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults({required this.query, required this.onClear});
  final String query;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        children: [
          Icon(Icons.search_off_rounded, size: 44, color: scheme.outline),
          const SizedBox(height: 10),
          const Text('No matching recipes',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            query.trim().isEmpty
                ? 'Try a different filter.'
                : 'No recipes match "$query".',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: onClear, child: const Text('Clear filters')),
        ],
      ),
    );
  }
}

class _EmptyRecipes extends StatelessWidget {
  const _EmptyRecipes({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(20),
            ),
            child:
                Icon(Icons.menu_book_rounded, size: 36, color: scheme.primary),
          ),
          const SizedBox(height: 14),
          const Text('No recipes yet',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(
            'Create a recipe to calculate ingredient cost per serving and keep menu pricing consistent.',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onAdd,
            icon: const Icon(Icons.add),
            label: const Text('Create first recipe'),
          ),
        ],
      ),
    );
  }
}
