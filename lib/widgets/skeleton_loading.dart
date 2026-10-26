import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';

class SkeletonLoading extends StatelessWidget {
  final double width;
  final double height;
  final double borderRadius;

  const SkeletonLoading({
    super.key,
    required this.width,
    required this.height,
    this.borderRadius = 8,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Shimmer.fromColors(
      baseColor: col.card,
      highlightColor: col.surface,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(borderRadius),
        ),
      ),
    );
  }
}

class SkeletonPostCard extends StatelessWidget {
  const SkeletonPostCard({super.key});

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    return Container(
      color: AppColors.of(context).bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Author row
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              children: [
                const SkeletonLoading(width: 36, height: 36, borderRadius: 18),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonLoading(width: 120, height: 12),
                      SizedBox(height: 5),
                      SkeletonLoading(width: 80, height: 10),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Square media block — matches real 1:1 post cards
          SkeletonLoading(width: screenWidth, height: screenWidth, borderRadius: 0),
          // Action row
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                SkeletonLoading(width: 44, height: 22, borderRadius: 11),
                SizedBox(width: 16),
                SkeletonLoading(width: 44, height: 22, borderRadius: 11),
                SizedBox(width: 16),
                SkeletonLoading(width: 44, height: 22, borderRadius: 11),
                Spacer(),
                SkeletonLoading(width: 28, height: 28, borderRadius: 14),
              ],
            ),
          ),
          // Divider line
          Divider(thickness: 6, color: AppColors.of(context).border),
        ],
      ),
    );
  }
}

class SkeletonCategoryItem extends StatelessWidget {
  const SkeletonCategoryItem({super.key});

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(right: 12),
      child: SkeletonLoading(width: 80, height: 36, borderRadius: 18),
    );
  }
}

class SkeletonCommentItem extends StatelessWidget {
  const SkeletonCommentItem({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SkeletonLoading(width: 32, height: 32, borderRadius: 16),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SkeletonLoading(width: 120, height: 14),
                const SizedBox(height: 8),
                const SkeletonLoading(width: double.infinity, height: 14),
                const SizedBox(height: 4),
                const SkeletonLoading(width: 180, height: 14),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SkeletonLoading(width: 40, height: 12),
                    const SizedBox(width: 24),
                    const SkeletonLoading(width: 30, height: 12),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SkeletonProfileHeader extends StatelessWidget {
  const SkeletonProfileHeader({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SkeletonLoading(width: 80, height: 80, borderRadius: 40),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SkeletonLoading(width: 150, height: 24),
                    const SizedBox(height: 8),
                    const SkeletonLoading(width: 100, height: 14),
                    const SizedBox(height: 16),
                    const SkeletonLoading(width: 100, height: 32, borderRadius: 8),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          const SkeletonLoading(width: double.infinity, height: 14),
          const SizedBox(height: 4),
          const SkeletonLoading(width: 200, height: 14),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _buildStatSkeleton(),
              _buildStatSkeleton(),
              _buildStatSkeleton(),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatSkeleton() {
    return Column(
      children: [
        const SkeletonLoading(width: 30, height: 20),
        const SizedBox(height: 4),
        const SkeletonLoading(width: 50, height: 10),
      ],
    );
  }
}

