# Gera os icones de lancador PNG (mipmap-mdpi ate mipmap-xxxhdpi) para o Praia Pedidos
# Design tropical vibrante: ceu/mar azul-turquesa, sol dourado, onda branca e guarda-sol de praia.

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = Split-Path -Parent $scriptDir

$targets = @(
    @{ Folder = "mipmap-mdpi";    Size = 48  },
    @{ Folder = "mipmap-hdpi";    Size = 72  },
    @{ Folder = "mipmap-xhdpi";   Size = 96  },
    @{ Folder = "mipmap-xxhdpi";  Size = 144 },
    @{ Folder = "mipmap-xxxhdpi"; Size = 192 }
)

function New-RoundedRectPath {
    param(
        [float]$X,
        [float]$Y,
        [float]$Width,
        [float]$Height,
        [float]$Radius
    )
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $d = [float]($Radius * 2.0)
    $path.AddArc($X, $Y, $d, $d, 180.0, 90.0)
    $path.AddArc([float]($X + $Width - $d), $Y, $d, $d, 270.0, 90.0)
    $path.AddArc([float]($X + $Width - $d), [float]($Y + $Height - $d), $d, $d, 0.0, 90.0)
    $path.AddArc($X, [float]($Y + $Height - $d), $d, $d, 90.0, 90.0)
    $path.CloseFigure()
    return $path
}

function New-BeachIcon {
    param(
        [int]$Size,
        [string]$OutputPath
    )

    $bmp = [System.Drawing.Bitmap]::new($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)

    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.Clear([System.Drawing.Color]::Transparent)

        $s = [float]$Size
        $pad = [float]($s * 0.04)
        $inner = [float]($s - ($pad * 2.0))
        $radius = [float]($s * 0.22)

        $clipPath = New-RoundedRectPath -X $pad -Y $pad -Width $inner -Height $inner -Radius $radius
        $g.SetClip($clipPath)

        # 1. Gradiente de ceu azul-turquesa tropical
        $skyRect = [System.Drawing.RectangleF]::new($pad, $pad, $inner, $inner)
        $skyBrush = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
            $skyRect,
            [System.Drawing.Color]::FromArgb(255, 2, 132, 199),   # #0284C7
            [System.Drawing.Color]::FromArgb(255, 34, 211, 238),  # #22D3EE
            [float]90.0
        )
        $g.FillRectangle($skyBrush, $skyRect)

        # 2. Sol dourado no canto superior direito com brilho suave
        $sunCx = [float]($s * 0.74)
        $sunCy = [float]($s * 0.26)
        $sunR = [float]($s * 0.13)

        $haloX = [float]($sunCx - ($sunR * 1.55))
        $haloY = [float]($sunCy - ($sunR * 1.55))
        $haloD = [float]($sunR * 3.1)
        $haloBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(75, 254, 240, 138))
        $g.FillEllipse($haloBrush, $haloX, $haloY, $haloD, $haloD)

        $sunX = [float]($sunCx - $sunR)
        $sunY = [float]($sunCy - $sunR)
        $sunD = [float]($sunR * 2.0)
        $sunRect = [System.Drawing.RectangleF]::new($sunX, $sunY, $sunD, $sunD)
        $sunBrush = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
            $sunRect,
            [System.Drawing.Color]::FromArgb(255, 254, 240, 138), # #FEF08A
            [System.Drawing.Color]::FromArgb(255, 245, 158, 11),  # #F59E0B
            [float]45.0
        )
        $g.FillEllipse($sunBrush, $sunRect)

        # 3. Mar azul-oceano profundo
        $seaPath = [System.Drawing.Drawing2D.GraphicsPath]::new()
        $seaPath.AddBezier(
            [float]($s * -0.05), [float]($s * 0.63),
            [float]($s * 0.28),  [float]($s * 0.54),
            [float]($s * 0.66),  [float]($s * 0.72),
            [float]($s * 1.05),  [float]($s * 0.60)
        )
        $seaPath.AddLine([float]($s * 1.05), $s, [float]($s * -0.05), $s)
        $seaPath.CloseFigure()

        $seaRect = [System.Drawing.RectangleF]::new([float]0.0, [float]($s * 0.54), $s, [float]($s * 0.46))
        $seaBrush = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
            $seaRect,
            [System.Drawing.Color]::FromArgb(255, 3, 105, 161),   # #0369A1
            [System.Drawing.Color]::FromArgb(255, 12, 74, 110),   # #0C4A6E
            [float]90.0
        )
        $g.FillPath($seaBrush, $seaPath)

        # 4. Espuma/onda branca estilizada
        $waveW = [float][Math]::Max(2.0, $s * 0.048)
        $wavePen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(245, 255, 255, 255), $waveW)
        $wavePen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $wavePen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawBezier(
            $wavePen,
            [float]($s * 0.02), [float]($s * 0.72),
            [float]($s * 0.30), [float]($s * 0.62),
            [float]($s * 0.64), [float]($s * 0.80),
            [float]($s * 0.98), [float]($s * 0.68)
        )

        # 5. Faixa suave de areia dourada na base
        $sandPath = [System.Drawing.Drawing2D.GraphicsPath]::new()
        $sandPath.AddBezier(
            [float]($s * -0.05), [float]($s * 0.84),
            [float]($s * 0.30),  [float]($s * 0.77),
            [float]($s * 0.68),  [float]($s * 0.90),
            [float]($s * 1.05),  [float]($s * 0.83)
        )
        $sandPath.AddLine([float]($s * 1.05), $s, [float]($s * -0.05), $s)
        $sandPath.CloseFigure()
        $sandBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 253, 230, 138)) # #FDE68A
        $g.FillPath($sandBrush, $sandPath)

        # 6. Guarda-sol tropical inclinado (haste + cupula listrada coral/branco)
        $state = $g.Save()
        $g.TranslateTransform([float]($s * 0.43), [float]($s * 0.48))
        $g.RotateTransform([float]-16.0)

        # Haste do guarda-sol
        $poleW = [float][Math]::Max(2.0, $s * 0.042)
        $polePen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(255, 254, 243, 199), $poleW)
        $polePen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $polePen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawLine($polePen, [float]0.0, [float](-$s * 0.14), [float]0.0, [float]($s * 0.37))

        # Cupula externa do guarda-sol (coral vibrante)
        $canopyW = [float]($s * 0.54)
        $canopyH = [float]($s * 0.36)
        $canopyX = [float](-$canopyW / 2.0)
        $canopyY = [float](-$canopyH * 0.45)

        $coralBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 249, 115, 22)) # #F97316
        $g.FillPie($coralBrush, $canopyX, $canopyY, $canopyW, $canopyH, [float]180.0, [float]180.0)

        # Faixas brancas centrais do guarda-sol
        $whiteBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::White)
        $stripeX = [float](-$canopyW * 0.24)
        $stripeW = [float]($canopyW * 0.48)
        $g.FillPie($whiteBrush, $stripeX, $canopyY, $stripeW, $canopyH, [float]180.0, [float]180.0)

        # Faixa vermelha/coral fina central
        $redBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 239, 68, 68)) # #EF4444
        $centerX = [float](-$canopyW * 0.09)
        $centerW = [float]($canopyW * 0.18)
        $g.FillPie($redBrush, $centerX, $canopyY, $centerW, $canopyH, [float]180.0, [float]180.0)

        # Pino superior do guarda-sol
        $pinR = [float][Math]::Max(1.5, $s * 0.025)
        $pinX = [float](-$pinR)
        $pinY = [float]($canopyY - ($pinR * 0.7))
        $pinD = [float]($pinR * 2.0)
        $g.FillEllipse($whiteBrush, $pinX, $pinY, $pinD, $pinD)

        $g.Restore($state)

        # Borda sutil brilhante no contorno do icone
        $g.ResetClip()
        $borderW = [float][Math]::Max(1.0, $s * 0.018)
        $borderPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(80, 255, 255, 255), $borderW)
        $g.DrawPath($borderPen, $clipPath)

        $dir = Split-Path -Parent $OutputPath
        if (-not (Test-Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }

        $bmp.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)

        # Limpeza explicita de recursos GDI+
        $borderPen.Dispose()
        $redBrush.Dispose()
        $whiteBrush.Dispose()
        $coralBrush.Dispose()
        $polePen.Dispose()
        $sandBrush.Dispose()
        $sandPath.Dispose()
        $wavePen.Dispose()
        $seaBrush.Dispose()
        $seaPath.Dispose()
        $sunBrush.Dispose()
        $haloBrush.Dispose()
        $skyBrush.Dispose()
        $clipPath.Dispose()
    } finally {
        $g.Dispose()
        $bmp.Dispose()
    }
}

foreach ($item in $targets) {
    $outPath = Join-Path $projectRoot ("res\" + $item.Folder + "\ic_launcher.png")
    New-BeachIcon -Size $item.Size -OutputPath $outPath
    Write-Host ("Gerado: {0} ({1}x{1})" -f $outPath, $item.Size)
}

Write-Host "Todos os icones do Praia Pedidos foram gerados com sucesso."
