"""CamBoard desktop prototype. Run: python camboard.py --camera 0 --mouse"""
import argparse, json, time
import cv2, numpy as np
try:
    import pyautogui
except ImportError:
    pyautogui = None

parser=argparse.ArgumentParser(); parser.add_argument('--camera',type=int,default=0); parser.add_argument('--mouse',action='store_true'); parser.add_argument('--threshold',type=int,default=180); args=parser.parse_args()
cap=cv2.VideoCapture(args.camera); cap.set(cv2.CAP_PROP_FRAME_WIDTH,1280); cap.set(cv2.CAP_PROP_FRAME_HEIGHT,720)
cal=[]; corners=None; drawing=[]; last=None
print('CamBoard: press c to calibrate, m to toggle mouse, q to quit.')
while True:
    ok,frame=cap.read()
    if not ok: break
    frame=cv2.flip(frame,1); hsv=cv2.cvtColor(frame,cv2.COLOR_BGR2HSV)
    # Red/orange marker mask; tune threshold/HSV for the classroom marker.
    b,g,r=cv2.split(frame); mask=((r>args.threshold)&(r>g*1.25)&(r>b*1.25)).astype(np.uint8)*255
    mask=cv2.medianBlur(mask,7); contours,_=cv2.findContours(mask,cv2.RETR_EXTERNAL,cv2.CHAIN_APPROX_SIMPLE)
    point=None
    if contours:
        c=max(contours,key=cv2.contourArea)
        if cv2.contourArea(c)>100:
            M=cv2.moments(c); point=(int(M['m10']/M['m00']),int(M['m01']/M['m00']))
    if point:
        cv2.circle(frame,point,14,(255,0,0),3)
        if corners is not None:
            src=np.float32([[corners[0][0],corners[0][1]],[corners[1][0],corners[1][1]],[corners[3][0],corners[3][1]],[corners[2][0],corners[2][1]]])
            dst=np.float32([[0,0],[frame.shape[1],0],[0,frame.shape[0]],[frame.shape[1],frame.shape[0]]])
            H=cv2.getPerspectiveTransform(src,dst); q=cv2.perspectiveTransform(np.float32([[point]]),H)[0][0]; q=np.clip(q,[0,0],[frame.shape[1]-1,frame.shape[0]-1]).astype(int)
            cv2.circle(frame,tuple(q),12,(0,255,0),2)
            if args.mouse and pyautogui: pyautogui.moveTo(int(q[0]*pyautogui.size().width/frame.shape[1]),int(q[1]*pyautogui.size().height/frame.shape[0]),_pause=False)
    cv2.putText(frame,'C: calibrate | M: mouse | Q: quit',(20,35),cv2.FONT_HERSHEY_SIMPLEX,.8,(255,255,255),2)
    cv2.imshow('CamBoard',frame); key=cv2.waitKey(1)&0xff
    if key==ord('q'): break
    if key==ord('m'): args.mouse=not args.mouse
    if key==ord('c'):
        print('Touch four points: top-left, top-right, bottom-right, bottom-left. Press space after each.')
        corners=[]
        while len(corners)<4:
            ok,f=cap.read(); f=cv2.flip(f,1); cv2.imshow('CamBoard',f); k=cv2.waitKey(1)&0xff
            if k==32:
                # use current detected point
                bb,g2,r2=cv2.split(f); mm=((r2>args.threshold)&(r2>g2*1.25)&(r2>bb*1.25)).astype(np.uint8)*255; cs,_=cv2.findContours(mm,cv2.RETR_EXTERNAL,cv2.CHAIN_APPROX_SIMPLE)
                if cs:
                    cc=max(cs,key=cv2.contourArea); mmom=cv2.moments(cc)
                    if mmom['m00']: corners.append((int(mmom['m10']/mmom['m00']),int(mmom['m01']/mmom['m00']))); print('saved',len(corners))
        with open('calibration.json','w') as f: json.dump(corners,f); print('Calibration saved.')
        corners=np.array(corners)
cap.release(); cv2.destroyAllWindows()
