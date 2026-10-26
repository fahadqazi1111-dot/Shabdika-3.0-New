// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../services/supabase_service.dart';
import 'discover_screen.dart';


class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key});

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final Set<int> _selectedIndices = {};
  bool _isLoading = false;

  final List<CategoryData> _categories = [
    CategoryData(name: "Poetry & Ghazal", desc: "Soulful Urdu Rhymes & Couplets", icon: "🖋️"),
    CategoryData(name: "Story", desc: "Fiction & narratives", icon: "📖"),
    CategoryData(name: "Audio", desc: "Your voice, your soul", icon: "🎙️"),
  ];


  Future<void> _handleContinue() async {
    if (_selectedIndices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please select at least one category")),
      );
      return;
    }

    setState(() => _isLoading = true);
    
    try {
      final selectedNames = _selectedIndices.map((i) => _categories[i].name).toList();
      await _supabaseService.updateCategories(selectedNames);
      
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => DiscoverScreen()),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Error saving preferences: $e")),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.of(context).bg,
      body: Column(
        children: [
          // Top Section
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
            decoration: const BoxDecoration(
              color: AppConstants.inkColor,
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(32),
                bottomRight: Radius.circular(32),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Step 2 of 3 · Categories",
                  style: GoogleFonts.dmSans(
                    fontSize: 11,
                    color: AppConstants.gold2Color,
                    letterSpacing: 1,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "What do you write?",
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  "Select all that apply — min. 1",
                  style: GoogleFonts.dmSans(
                    fontSize: 13,
                    color: Colors.white.withOpacity(0.55),
                  ),
                ),
                const SizedBox(height: 14),
                // Progress Bar
                Container(
                  height: 3,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: 0.66,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(
                    "${_selectedIndices.length} selected",
                    style: GoogleFonts.dmSans(
                      fontSize: 12,
                      color: AppConstants.goldColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                      childAspectRatio: 1.1,
                    ),
                    itemCount: _categories.length,
                    itemBuilder: (context, index) {
                      final isSelected = _selectedIndices.contains(index);
                      return _buildCategoryItem(index, isSelected);
                    },
                  ),
                ],
              ),
            ),
          ),
          
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              children: [
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _handleContinue,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Text(
                            "Continue →",
                            style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w500),
                          ),
                  ),
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: _isLoading ? null : () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (context) => const DiscoverScreen()),
                  ),
                  child: Text(
                    "Skip for now",
                    style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.mutedColor),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryItem(int index, bool isSelected) {
    final category = _categories[index];
    return GestureDetector(
      onTap: () {
        setState(() {
          if (isSelected) {
            _selectedIndices.remove(index);
          } else {
            _selectedIndices.add(index);
          }
        });
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? AppConstants.goldColor.withValues(alpha: 0.08) : AppColors.of(context).card,
          border: Border.all(
            color: isSelected ? AppConstants.goldColor : AppColors.of(context).border,
            width: isSelected ? 1.5 : 1,
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isSelected ? AppConstants.goldColor : AppColors.of(context).surface,
              ),
              child: Center(
                child: Text(category.icon, style: const TextStyle(fontSize: 22)),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              category.name,
              style: GoogleFonts.dmSans(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.of(context).text,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              category.desc,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                fontSize: 11,
                color: AppColors.of(context).muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CategoryData {
  final String name;
  final String desc;
  final String icon;

  CategoryData({required this.name, required this.desc, required this.icon});
}