import 'package:flutter/material.dart';

/// The agreed Dayshield symbol (a D inside a shield ring), traced to vector
/// paths so the auth screen and the Android adaptive icon share one artwork
/// without a bundled raster asset.
class DayshieldLogo extends StatelessWidget {
  const DayshieldLogo({super.key, this.size = 72, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _DayshieldLogoPainter(
          color ?? Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
  }
}

class _DayshieldLogoPainter extends CustomPainter {
  const _DayshieldLogoPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 800;
    canvas.scale(scale, scale);
    final path = Path();
    path.moveTo(394.93, 66.34);
    path.lineTo(409.97, 66.34);
    path.lineTo(421.41, 67.65);
    path.lineTo(430.56, 67.65);
    path.lineTo(436.44, 68.95);
    path.lineTo(442.32, 68.95);
    path.quadraticBezierTo(445.62, 70.72, 451.14, 70.26);
    path.lineTo(455.07, 71.57);
    path.lineTo(458.99, 71.57);
    path.quadraticBezierTo(461.27, 73.2, 465.52, 72.88);
    path.lineTo(468.79, 74.18);
    path.lineTo(471.73, 74.18);
    path.quadraticBezierTo(473.33, 75.85, 476.96, 75.49);
    path.lineTo(479.58, 76.8);
    path.lineTo(482.19, 76.8);
    path.lineTo(484.8, 78.1);
    path.lineTo(500.16, 82.03);
    path.lineTo(502.45, 83.33);
    path.lineTo(504.41, 83.33);
    path.lineTo(533.17, 94.12);
    path.quadraticBezierTo(597.91, 123.17, 643.14, 171.73);
    path.quadraticBezierTo(688.17, 219.18, 713.73, 286.11);
    path.lineTo(719.28, 302.45);
    path.lineTo(719.28, 304.41);
    path.lineTo(724.18, 320.1);
    path.lineTo(725.82, 329.58);
    path.lineTo(727.12, 333.17);
    path.lineTo(727.12, 336.11);
    path.lineTo(728.43, 339.71);
    path.lineTo(728.43, 342.97);
    path.lineTo(729.74, 346.57);
    path.quadraticBezierTo(729.31, 352.06, 731.05, 355.39);
    path.lineTo(731.05, 360.62);
    path.lineTo(732.35, 366.5);
    path.lineTo(732.35, 374.35);
    path.lineTo(733.66, 384.15);
    path.lineTo(733.66, 413.56);
    path.lineTo(732.35, 424.67);
    path.lineTo(732.35, 431.54);
    path.lineTo(731.05, 437.42);
    path.lineTo(731.05, 442.97);
    path.lineTo(729.74, 447.88);
    path.lineTo(729.74, 451.8);
    path.quadraticBezierTo(728.04, 454.51, 728.43, 459.31);
    path.lineTo(727.12, 463.24);
    path.lineTo(727.12, 466.5);
    path.lineTo(724.51, 475.98);
    path.lineTo(724.51, 478.92);
    path.lineTo(715.03, 510.62);
    path.lineTo(703.59, 539.38);
    path.quadraticBezierTo(675.52, 599.54, 629.9, 642.16);
    path.quadraticBezierTo(591.76, 679.35, 540.69, 703.59);
    path.lineTo(515.85, 714.05);
    path.lineTo(487.75, 723.2);
    path.lineTo(485.46, 723.2);
    path.lineTo(477.61, 725.82);
    path.lineTo(474.67, 725.82);
    path.lineTo(471.73, 727.12);
    path.quadraticBezierTo(467.78, 726.76, 465.85, 728.43);
    path.lineTo(462.58, 728.43);
    path.lineTo(452.45, 731.05);
    path.quadraticBezierTo(446.96, 730.62, 443.63, 732.35);
    path.lineTo(432.19, 733.01);
    path.lineTo(431.05, 731.54);
    path.lineTo(431.05, 685.13);
    path.lineTo(431.7, 683.66);
    path.quadraticBezierTo(446.96, 672.91, 464.22, 663.73);
    path.lineTo(478.59, 659.8);
    path.lineTo(496.9, 653.27);
    path.quadraticBezierTo(515.85, 645.59, 532.84, 635.95);
    path.quadraticBezierTo(564.48, 617.58, 589.54, 592.65);
    path.quadraticBezierTo(628.1, 555.07, 650.65, 501.47);
    path.lineTo(655.88, 487.75);
    path.lineTo(661.11, 470.75);
    path.lineTo(661.11, 468.14);
    path.lineTo(662.42, 465.52);
    path.lineTo(662.42, 462.91);
    path.lineTo(663.73, 459.64);
    path.lineTo(663.73, 456.7);
    path.lineTo(666.34, 446.57);
    path.lineTo(666.34, 442.65);
    path.lineTo(667.65, 438.73);
    path.quadraticBezierTo(667.12, 432.32, 668.95, 428.27);
    path.lineTo(668.95, 420.42);
    path.lineTo(670.26, 407.68);
    path.lineTo(670.26, 391.67);
    path.quadraticBezierTo(668.53, 382.78, 668.95, 371.73);
    path.lineTo(663.73, 340.69);
    path.lineTo(658.5, 321.08);
    path.lineTo(650.65, 298.86);
    path.quadraticBezierTo(627.94, 245.59, 589.71, 207.84);
    path.quadraticBezierTo(552.65, 170.72, 499.84, 149.35);
    path.lineTo(472.71, 140.2);
    path.lineTo(443.95, 133.66);
    path.quadraticBezierTo(438.27, 134.12, 434.8, 132.35);
    path.lineTo(429.25, 132.35);
    path.lineTo(423.37, 131.05);
    path.lineTo(392.97, 130.39);
    path.quadraticBezierTo(385.69, 131.6, 376.63, 131.05);
    path.quadraticBezierTo(371.83, 132.78, 364.87, 132.35);
    path.lineTo(359.97, 133.66);
    path.lineTo(355.39, 133.66);
    path.lineTo(325.98, 140.2);
    path.quadraticBezierTo(294.02, 149.74, 267.81, 165.03);
    path.lineTo(167.48, 165.03);
    path.lineTo(166.34, 164.22);
    path.lineTo(166.67, 162.58);
    path.lineTo(171.41, 157.52);
    path.quadraticBezierTo(214.41, 116.05, 274.02, 91.18);
    path.lineTo(310.95, 78.43);
    path.lineTo(327.94, 74.18);
    path.lineTo(337.09, 72.88);
    path.lineTo(340.36, 71.57);
    path.lineTo(344.61, 71.57);
    path.lineTo(348.86, 70.26);
    path.lineTo(353.1, 70.26);
    path.lineTo(358.01, 68.95);
    path.quadraticBezierTo(364.77, 69.35, 369.44, 67.65);
    path.lineTo(394.93, 66.34);
    path.close();
    path.moveTo(132.52, 202.29);
    path.lineTo(421.08, 202.29);
    path.lineTo(429.25, 203.59);
    path.lineTo(434.8, 203.59);
    path.quadraticBezierTo(438.99, 205.29, 444.93, 205.23);
    path.lineTo(447.22, 206.21);
    path.lineTo(450.49, 206.21);
    path.lineTo(453.76, 207.52);
    path.lineTo(456.37, 207.52);
    path.lineTo(464.87, 210.13);
    path.lineTo(467.16, 210.13);
    path.lineTo(483.17, 215.36);
    path.lineTo(501.47, 223.53);
    path.quadraticBezierTo(532.39, 239.35, 554.9, 263.56);
    path.quadraticBezierTo(580.23, 291.18, 594.77, 329.58);
    path.lineTo(600.33, 347.22);
    path.lineTo(605.56, 372.06);
    path.quadraticBezierTo(605.07, 378.92, 606.86, 383.5);
    path.lineTo(607.19, 405.72);
    path.lineTo(606.54, 422.71);
    path.lineTo(602.94, 447.22);
    path.lineTo(595.1, 474.02);
    path.lineTo(588.56, 490.03);
    path.quadraticBezierTo(568.14, 533.5, 534.48, 563.73);
    path.quadraticBezierTo(506.05, 590.03, 471.73, 610.46);
    path.quadraticBezierTo(451.14, 622.39, 428.92, 632.68);
    path.lineTo(408.66, 640.85);
    path.lineTo(399.84, 643.46);
    path.quadraticBezierTo(358.27, 628.82, 323.04, 607.84);
    path.quadraticBezierTo(288.59, 587.88, 261.76, 560.29);
    path.lineTo(251.47, 548.69);
    path.lineTo(249.51, 547.71);
    path.lineTo(240.03, 547.39);
    path.lineTo(174.67, 547.71);
    path.lineTo(174.18, 548.2);
    path.quadraticBezierTo(189.8, 573.27, 210.62, 593.14);
    path.quadraticBezierTo(233.1, 615.42, 260.95, 632.35);
    path.lineTo(291.01, 648.04);
    path.lineTo(317.48, 658.5);
    path.quadraticBezierTo(326.99, 660.26, 334.8, 663.73);
    path.lineTo(356.05, 675.49);
    path.lineTo(368.63, 684.15);
    path.lineTo(368.95, 731.54);
    path.lineTo(368.14, 732.68);
    path.lineTo(358.99, 732.35);
    path.quadraticBezierTo(355.33, 730.62, 349.51, 731.05);
    path.lineTo(338.4, 728.43);
    path.lineTo(333.82, 728.1);
    path.lineTo(331.86, 727.12);
    path.lineTo(328.92, 727.12);
    path.lineTo(325.65, 725.82);
    path.lineTo(323.04, 725.82);
    path.lineTo(314.87, 723.2);
    path.lineTo(312.58, 723.2);
    path.lineTo(280.23, 712.42);
    path.lineTo(257.03, 702.29);
    path.quadraticBezierTo(202.91, 676.01, 163.07, 635.46);
    path.quadraticBezierTo(134.15, 606.7, 112.42, 570.75);
    path.quadraticBezierTo(101.73, 552.35, 92.81, 532.19);
    path.lineTo(80.72, 500.16);
    path.lineTo(80.72, 498.2);
    path.lineTo(76.8, 485.78);
    path.lineTo(77.94, 483.99);
    path.lineTo(225.98, 483.99);
    path.lineTo(228.92, 483.66);
    path.lineTo(229.74, 482.84);
    path.lineTo(229.74, 309.97);
    path.lineTo(230.88, 308.5);
    path.lineTo(299.18, 308.5);
    path.lineTo(301.96, 309.97);
    path.lineTo(302.29, 481.21);
    path.lineTo(304.9, 491.99);
    path.lineTo(308.82, 501.47);
    path.quadraticBezierTo(314.54, 511.76, 322.71, 519.61);
    path.quadraticBezierTo(341.14, 535.98, 363.56, 548.37);
    path.lineTo(383.82, 559.15);
    path.lineTo(396.9, 564.38);
    path.lineTo(401.47, 565.03);
    path.quadraticBezierTo(456.54, 543.3, 493.79, 503.76);
    path.quadraticBezierTo(511.8, 483.69, 522.55, 456.37);
    path.lineTo(527.78, 440.36);
    path.lineTo(527.78, 438.07);
    path.lineTo(529.08, 435.13);
    path.quadraticBezierTo(528.79, 430.75, 530.39, 428.27);
    path.quadraticBezierTo(530.03, 422.35, 531.7, 418.46);
    path.lineTo(532.03, 402.12);
    path.lineTo(531.7, 388.4);
    path.quadraticBezierTo(530.07, 384.31, 530.39, 378.27);
    path.lineTo(527.78, 365.2);
    path.lineTo(523.86, 352.78);
    path.quadraticBezierTo(513.79, 325.1, 494.28, 306.86);
    path.quadraticBezierTo(480.62, 292.91, 461.93, 283.99);
    path.lineTo(445.59, 277.45);
    path.lineTo(443.63, 277.45);
    path.lineTo(436.11, 274.84);
    path.quadraticBezierTo(431.8, 275.23, 429.58, 273.53);
    path.lineTo(425.65, 273.53);
    path.lineTo(421.41, 272.22);
    path.lineTo(415.2, 272.22);
    path.lineTo(406.37, 270.92);
    path.lineTo(164.54, 270.92);
    path.lineTo(162.42, 272.71);
    path.lineTo(148.04, 301.8);
    path.lineTo(141.5, 320.42);
    path.lineTo(136.27, 339.38);
    path.lineTo(131.05, 370.75);
    path.lineTo(131.05, 378.59);
    path.lineTo(129.74, 390.69);
    path.lineTo(129.74, 409.31);
    path.quadraticBezierTo(131.34, 418.99, 131.05, 430.56);
    path.lineTo(129.9, 431.7);
    path.lineTo(68.79, 431.7);
    path.lineTo(67.32, 430.56);
    path.lineTo(66.34, 425);
    path.lineTo(66.34, 378.27);
    path.lineTo(67.65, 370.1);
    path.lineTo(67.65, 363.56);
    path.lineTo(68.95, 358.33);
    path.lineTo(68.95, 353.76);
    path.lineTo(71.57, 341.67);
    path.lineTo(71.9, 336.76);
    path.lineTo(72.88, 334.8);
    path.lineTo(72.88, 331.86);
    path.lineTo(74.18, 328.27);
    path.lineTo(74.18, 325.65);
    path.lineTo(78.1, 310.29);
    path.lineTo(86.27, 285.78);
    path.quadraticBezierTo(103.79, 239.08, 131.54, 202.61);
    path.lineTo(132.52, 202.29);
    path.close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DayshieldLogoPainter oldDelegate) =>
      oldDelegate.color != color;
}
