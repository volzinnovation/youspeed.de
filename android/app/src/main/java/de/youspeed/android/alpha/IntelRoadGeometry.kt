package de.youspeed.android.alpha

import kotlin.math.*

internal data class IntelRoadCrop(val sourceWidth:Int,val sourceHeight:Int,val horizon:Double,
    val roadBottomY:Double=VisualRoadCalibration.DEFAULT_ROAD_BOTTOM_Y) {
    val scale=WIDTH.toDouble()/sourceWidth
    val scaledHeight=sourceHeight*scale
    private val desired=scaledHeight*horizon-HEIGHT*0.42
    val top=(if(desired>=0)floor(desired+0.5) else ceil(desired-0.5)).coerceIn(min(0.0,scaledHeight-HEIGHT),max(0.0,scaledHeight-HEIGHT))
    val first=ceil(scaledHeight*horizon-top).toInt().coerceIn(0,HEIGHT)
    private val bottom=if(roadBottomY.isFinite())roadBottomY.coerceIn(horizon+0.05,1.0) else VisualRoadCalibration.DEFAULT_ROAD_BOTTOM_Y
    val end=floor(scaledHeight*bottom-top).toInt().coerceIn(first,HEIGHT)
    val roadRows=first until end
    val lowerCleanupStartY=(scaledHeight*0.70-top)/(HEIGHT-1)
    fun sourcePoint(point:LanePoint)=LanePoint(point.x,(top+point.y*(HEIGHT-1)+0.5)/scaledHeight)
    companion object { const val WIDTH=896; const val HEIGHT=512 }
}

internal data class RoadMaskOutline(val rows:List<Row>) {
    data class Row(val left:LanePoint,val right:LanePoint) {
        val center get()=LanePoint((left.x+right.x)/2,left.y)
    }
    companion object {
        fun trace(width:Int,height:Int,imageRows:IntRange=0 until height,lowerCleanupStartY:Double?=null,
                  isRoad:(Int,Int)->Boolean):RoadMaskOutline? {
            if(width<2 || height<3 || imageRows.count()<3 || imageRows.first<0 || imageRows.last>=height)return null
            val nearCamera=imageRows.last+1-height/3
            val minimumSpan=max(2,width/100);val step=max(1,height/64);val center=width/2
            val rows=mutableListOf<Row>();var previous:IntRange?=null
            for(y in imageRows.last downTo imageRows.first step step) {
                var selected:IntRange?=null;var bestDistance=width;var x=0
                while(x<width) {
                    if(!isRoad(x,y)){x++;continue}
                    val start=x;do{x++}while(x<width && isRoad(x,y))
                    if(x-start<minimumSpan)continue
                    val prior=previous
                    if(prior!=null) {
                        if(start>prior.last || x<=prior.first)continue
                        selected=(selected?.first?:start) until x
                    } else {
                        val distance=max(0,max(start-center,center-(x-1)))
                        if(distance<bestDistance){selected=start until x;bestDistance=distance}
                    }
                }
                val span=selected
                if(span==null || (previous==null && (y<nearCamera || bestDistance>width/6))) {
                    if(previous!=null || y<nearCamera)break
                    continue
                }
                val rowY=y.toDouble()/(height-1)
                val last=rows.lastOrNull()
                if(lowerCleanupStartY!=null && rowY>=lowerCleanupStartY && last!=null) {
                    val dy=abs(last.left.y-rowY)
                    val expansion=span.count().toDouble()/width-(last.right.x-last.left.x)
                    // Preserve steep but narrowing perspective; only trim an opening dashboard seed.
                    if(expansion>max(0.035,2*dy))rows.clear()
                }
                rows+=Row(LanePoint(span.first.toDouble()/width,rowY),LanePoint((span.last+1).toDouble()/width,rowY))
                previous=span
            }
            return rows.takeIf{it.size>=3}?.let(::RoadMaskOutline)
        }
    }
}

internal data class IntelRoadOverlay(val outline:RoadMaskOutline,val centerMarkings:List<List<LanePoint>>) {
    companion object {
        fun centerMarkings(outline:RoadMaskOutline,width:Int,height:Int,isPaint:(Int,Int)->Boolean):List<List<LanePoint>> {
            val segments=mutableListOf<List<LanePoint>>();var segment=mutableListOf<LanePoint>();var previousX:Int?=null;var previousMiddle:Double?=null
            fun endSegment(){if(segment.size>=4)segments+=segment.toList();segment=mutableListOf();previousX=null;previousMiddle=null}
            for((lower,upper) in outline.rows.zipWithNext()) {
                val first=(lower.left.y*(height-1)).roundToInt();val last=(upper.left.y*(height-1)).roundToInt()
                for(y in first downTo (last+1) step 4) {
                    val fraction=(first-y).toDouble()/(first-last)
                    val left=(lower.left.x+fraction*(upper.left.x-lower.left.x))*width
                    val right=(lower.right.x+fraction*(upper.right.x-lower.right.x))*width
                    val span=right-left
                    if(span<width*0.025){endSegment();continue}
                    val middle=(left+right)/2;val end=(right-span*0.25).toInt();var x=(left+span*0.25).toInt()
                    var candidate:Int?=null;var bestScore=Double.POSITIVE_INFINITY
                    while(x<end) {
                        if(!isPaint(x,y)){x++;continue}
                        val start=x;do{x++}while(x<end && isPaint(x,y))
                        if(x-start>=(width*0.075).toInt())continue
                        val center=(start+x-1)/2
                        val score=abs(center-middle)+(previousX?.let{0.85*abs(center-it)}?:0.0)
                        if(score<bestScore){bestScore=score;candidate=center}
                    }
                    val chosen=candidate
                    if(chosen==null){endSegment();continue}
                    val priorX=previousX;val priorMiddle=previousMiddle
                    if(priorX!=null && priorMiddle!=null && abs((chosen-priorX)-(middle-priorMiddle))>max(2.0,width*0.008))endSegment()
                    if(previousX?.let{abs(chosen-it)>width/32}==true)endSegment()
                    segment+=LanePoint((chosen+0.5)/width,y.toDouble()/(height-1));previousX=chosen;previousMiddle=middle
                }
            }
            endSegment();return segments
        }
    }
}

internal object IntelPaintContrast {
    fun luma(red:Int,green:Int,blue:Int)=(54*red+183*green+19*blue)/256.0
    fun qualifies(probability:Double,red:Int,green:Int,blue:Int,adjacentRoadLuma:List<Double>):Boolean {
        if(!probability.isFinite() || probability<0.52 || listOf(red,green,blue).any{it !in 0..255})return false
        val brightness=luma(red,green,blue);val background=adjacentRoadLuma.filter{it.isFinite() && it in 0.0..255.0}.sorted()
        if(brightness<32 || background.size<2 || maxOf(red,green,blue)-minOf(red,green,blue)>max(27.0,brightness*0.25))return false
        val median=background[background.size/2]
        return brightness-median>=max(8.0,median*0.08)
    }
}

internal class IntelCenterMarkingTracker {
    private var previous=emptyList<List<LanePoint>>()
    private var timestamp:Double?=null;private var scope:String?=null
    fun reset(){previous=emptyList();timestamp=null;scope=null}
    fun update(segments:List<List<LanePoint>>,capturedAtSeconds:Double,scopeKey:String):List<List<LanePoint>> {
        if(!capturedAtSeconds.isFinite() || scopeKey.isEmpty()){reset();return emptyList()}
        val current=segments.filter{it.size>=4 && it.all{p->p.x.isFinite() && p.y.isFinite() && p.x in 0.0..1.0 && p.y in 0.0..1.0}}
        val fresh=scope==scopeKey && timestamp?.let{capturedAtSeconds>it && capturedAtSeconds-it<=0.35}==true
        timestamp=capturedAtSeconds;scope=scopeKey
        if(current.isEmpty() || !fresh){previous=current;return current}
        val oldPoints=previous.flatten()
        val smoothed=current.map{segment->segment.map{point->
            val old=oldPoints.filter{abs(it.y-point.y)<=0.012 && abs(it.x-point.x)<=0.035}
                .minByOrNull{abs(it.y-point.y)+abs(it.x-point.x)}
            if(old==null)point else LanePoint(point.x+(0.35*(old.x-point.x)).coerceIn(-0.008,0.008),point.y)
        }}
        previous=smoothed;return smoothed
    }
}
