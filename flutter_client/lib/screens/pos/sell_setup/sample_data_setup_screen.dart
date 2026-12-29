import 'package:flutter/material.dart';

import '../../../widgets/settings/sample_data_section.dart';
import '../../../widgets/settings/settings_page.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Cửa hàng › Dữ liệu mẫu (mục chỉ hiện với người có quyền sửa «Tham số hệ thống»).
class SampleDataSetupScreen extends StatelessWidget {
  const SampleDataSetupScreen({super.key});

  @override
  Widget build(BuildContext context) => sellPageShell(
        context,
        title: 'Dữ liệu mẫu',
        page: const SettingsPage(
          title: 'Dữ liệu mẫu',
          icon: Icons.dataset_outlined,
          children: [SampleDataSection()],
        ),
      );
}
