`timescale 1 ps / 1 ps
// XSim 2022.2 ile gate-level timing simülasyonu için timing modelleri: LUT1, LUT2, LUT3 ve CARRY4.
//
// Neden: XSim 2022.2 başarılı bir SDF annotation bildirir, ama her gecikmeyi uygulamaz
// (scripts/gate_cell_check.py ile ölçüldü, bkz. docs/verification/evidence/pk008f/RESULT.txt):
//   1. LUT1, LUT2, LUT3: bir primitive (UDP) çıkış portunu doğrudan sürer; yol gecikmesi 0 ps olur.
//      LUT4, LUT5 ve LUT6'da çıkıştan önce bir assign vardır ve gecikmelerini korurlar.
//   2. CARRY4: her vektör port çifti için tek bir gecikme ve bir vektör portun önünde wire gecikmesi yok.
// Bu modeller kütüphane hücrelerinin portlarına, parametrelerine, fonksiyonuna ve yollarına sahiptir.
// simprims_ver'den önce aranan work kütüphanesine derlenirler. Üretici kütüphanesi değiştirilmez.

module LUT1 #(parameter LOC = "UNPLACED", parameter [1:0] INIT = 2'h0)
             (output O, input I0);
  // ?: kütüphane modelinde olduğu gibi, bilinmeyen giriş önemli değilse bilinen bir çıkış verir
  assign O = I0 ? INIT[1] : INIT[0];
  specify
    (I0 => O) = (0:0:0, 0:0:0);
    specparam PATHPULSE$ = 0;
  endspecify
endmodule

module LUT2 #(parameter LOC = "UNPLACED", parameter [3:0] INIT = 4'h0)
             (output O, input I0, input I1);
  wire [1:0] m;
  assign m[0] = I0 ? INIT[1] : INIT[0];
  assign m[1] = I0 ? INIT[3] : INIT[2];
  assign O = I1 ? m[1] : m[0];
  specify
    (I0 => O) = (0:0:0, 0:0:0);
    (I1 => O) = (0:0:0, 0:0:0);
    specparam PATHPULSE$ = 0;
  endspecify
endmodule

module LUT3 #(parameter LOC = "UNPLACED", parameter [7:0] INIT = 8'h00)
             (output O, input I0, input I1, input I2);
  wire [3:0] m;
  wire [1:0] n;
  assign m[0] = I0 ? INIT[1] : INIT[0];
  assign m[1] = I0 ? INIT[3] : INIT[2];
  assign m[2] = I0 ? INIT[5] : INIT[4];
  assign m[3] = I0 ? INIT[7] : INIT[6];
  assign n[0] = I1 ? m[1] : m[0];
  assign n[1] = I1 ? m[3] : m[2];
  assign O = I2 ? n[1] : n[0];
  specify
    (I0 => O) = (0:0:0, 0:0:0);
    (I1 => O) = (0:0:0, 0:0:0);
    (I2 => O) = (0:0:0, 0:0:0);
    specparam PATHPULSE$ = 0;
  endspecify
endmodule

// CARRY4'ün vektör portları vardır. XSim 2022.2 her vektör port çifti için tek bir gecikme tutar (SDF
// dosyasındaki son IOPATH geçerli olur) ve vektör portların önündeki wire gecikmelerini yok sayar. Bu yüzden
// yollar skaler portlu bir iç hücrededir. scripts/gate_replay.py SDF girdilerini yeniden adlandırır: x hücresinin
// "S[2]"si x/t hücresinin "S2"si olur. Hiçbir gecikme değeri değiştirilmez.
module CARRY4 #(parameter LOC = "UNPLACED")
               (output [3:0] CO, output [3:0] O, input CI, input CYINIT, input [3:0] DI, input [3:0] S);
  // Önce kendi skaler net'leri, sonra assign: doğrudan bağlantı çıkışları yine tek bir vektör net'te birleştirirdi.
  wire co0, co1, co2, co3, o0, o1, o2, o3;
  carry4_timing t (.CO0(co0), .CO1(co1), .CO2(co2), .CO3(co3), .O0(o0), .O1(o1), .O2(o2), .O3(o3),
                   .CI(CI), .CYINIT(CYINIT), .DI0(DI[0]), .DI1(DI[1]), .DI2(DI[2]), .DI3(DI[3]),
                   .S0(S[0]), .S1(S[1]), .S2(S[2]), .S3(S[3]));
  assign CO = {co3, co2, co1, co0};
  assign O  = {o3, o2, o1, o0};
endmodule

module carry4_timing (output CO0, output CO1, output CO2, output CO3, output O0, output O1, output O2, output O3,
                      input CI, input CYINIT, input DI0, input DI1, input DI2, input DI3,
                      input S0, input S1, input S2, input S3);
  // gecikmesiz carry'ler: SDF dosyasındaki her yol gecikmesi bir girişten bir çıkışa gider
  wire c0 = ((CI !== 1'bz) && CI) || ((CYINIT !== 1'bz) && CYINIT);   // açık bir pin, kütüphanede olduğu gibi 0 sayılır
  wire c1 = (S0 & c0) | (~S0 & DI0);
  wire c2 = (S1 & c1) | (~S1 & DI1);
  wire c3 = (S2 & c2) | (~S2 & DI2);
  wire c4 = (S3 & c3) | (~S3 & DI3);
  assign CO0 = c1;
  assign CO1 = c2;
  assign CO2 = c3;
  assign CO3 = c4;
  assign O0 = S0 ^ c0;
  assign O1 = S1 ^ c1;
  assign O2 = S2 ^ c2;
  assign O3 = S3 ^ c3;
  specify
    (CI => O0) = (0:0:0, 0:0:0); (CI => O1) = (0:0:0, 0:0:0); (CI => O2) = (0:0:0, 0:0:0); (CI => O3) = (0:0:0, 0:0:0);
    (CI => CO0) = (0:0:0, 0:0:0); (CI => CO1) = (0:0:0, 0:0:0); (CI => CO2) = (0:0:0, 0:0:0); (CI => CO3) = (0:0:0, 0:0:0);
    (CYINIT => O0) = (0:0:0, 0:0:0); (CYINIT => O1) = (0:0:0, 0:0:0); (CYINIT => O2) = (0:0:0, 0:0:0); (CYINIT => O3) = (0:0:0, 0:0:0);
    (CYINIT => CO0) = (0:0:0, 0:0:0); (CYINIT => CO1) = (0:0:0, 0:0:0); (CYINIT => CO2) = (0:0:0, 0:0:0); (CYINIT => CO3) = (0:0:0, 0:0:0);
    (DI0 => O0) = (0:0:0, 0:0:0); (DI0 => O1) = (0:0:0, 0:0:0); (DI0 => O2) = (0:0:0, 0:0:0); (DI0 => O3) = (0:0:0, 0:0:0);
    (DI0 => CO0) = (0:0:0, 0:0:0); (DI0 => CO1) = (0:0:0, 0:0:0); (DI0 => CO2) = (0:0:0, 0:0:0); (DI0 => CO3) = (0:0:0, 0:0:0);
    (DI1 => O0) = (0:0:0, 0:0:0); (DI1 => O1) = (0:0:0, 0:0:0); (DI1 => O2) = (0:0:0, 0:0:0); (DI1 => O3) = (0:0:0, 0:0:0);
    (DI1 => CO0) = (0:0:0, 0:0:0); (DI1 => CO1) = (0:0:0, 0:0:0); (DI1 => CO2) = (0:0:0, 0:0:0); (DI1 => CO3) = (0:0:0, 0:0:0);
    (DI2 => O0) = (0:0:0, 0:0:0); (DI2 => O1) = (0:0:0, 0:0:0); (DI2 => O2) = (0:0:0, 0:0:0); (DI2 => O3) = (0:0:0, 0:0:0);
    (DI2 => CO0) = (0:0:0, 0:0:0); (DI2 => CO1) = (0:0:0, 0:0:0); (DI2 => CO2) = (0:0:0, 0:0:0); (DI2 => CO3) = (0:0:0, 0:0:0);
    (DI3 => O0) = (0:0:0, 0:0:0); (DI3 => O1) = (0:0:0, 0:0:0); (DI3 => O2) = (0:0:0, 0:0:0); (DI3 => O3) = (0:0:0, 0:0:0);
    (DI3 => CO0) = (0:0:0, 0:0:0); (DI3 => CO1) = (0:0:0, 0:0:0); (DI3 => CO2) = (0:0:0, 0:0:0); (DI3 => CO3) = (0:0:0, 0:0:0);
    (S0 => O0) = (0:0:0, 0:0:0); (S0 => O1) = (0:0:0, 0:0:0); (S0 => O2) = (0:0:0, 0:0:0); (S0 => O3) = (0:0:0, 0:0:0);
    (S0 => CO0) = (0:0:0, 0:0:0); (S0 => CO1) = (0:0:0, 0:0:0); (S0 => CO2) = (0:0:0, 0:0:0); (S0 => CO3) = (0:0:0, 0:0:0);
    (S1 => O0) = (0:0:0, 0:0:0); (S1 => O1) = (0:0:0, 0:0:0); (S1 => O2) = (0:0:0, 0:0:0); (S1 => O3) = (0:0:0, 0:0:0);
    (S1 => CO0) = (0:0:0, 0:0:0); (S1 => CO1) = (0:0:0, 0:0:0); (S1 => CO2) = (0:0:0, 0:0:0); (S1 => CO3) = (0:0:0, 0:0:0);
    (S2 => O0) = (0:0:0, 0:0:0); (S2 => O1) = (0:0:0, 0:0:0); (S2 => O2) = (0:0:0, 0:0:0); (S2 => O3) = (0:0:0, 0:0:0);
    (S2 => CO0) = (0:0:0, 0:0:0); (S2 => CO1) = (0:0:0, 0:0:0); (S2 => CO2) = (0:0:0, 0:0:0); (S2 => CO3) = (0:0:0, 0:0:0);
    (S3 => O0) = (0:0:0, 0:0:0); (S3 => O1) = (0:0:0, 0:0:0); (S3 => O2) = (0:0:0, 0:0:0); (S3 => O3) = (0:0:0, 0:0:0);
    (S3 => CO0) = (0:0:0, 0:0:0); (S3 => CO1) = (0:0:0, 0:0:0); (S3 => CO2) = (0:0:0, 0:0:0); (S3 => CO3) = (0:0:0, 0:0:0);
    specparam PATHPULSE$ = 0;
  endspecify
endmodule
