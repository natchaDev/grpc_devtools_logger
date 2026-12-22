import 'package:devtools_extensions/devtools_extensions.dart';
import 'package:material_ui/material_ui.dart';

import 'src/grpc_logger_screen.dart';

void main() {
  runApp(const GrpcLoggerDevToolsExtension());
}

class GrpcLoggerDevToolsExtension extends StatelessWidget {
  const GrpcLoggerDevToolsExtension({super.key});

  @override
  Widget build(BuildContext context) {
    return const DevToolsExtension(child: GrpcLoggerScreen());
  }
}
